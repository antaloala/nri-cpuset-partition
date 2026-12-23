# Systemd settings for CPU isolation

Kubernetes does not keep operating system daemons out of the shared pool or the range of cores assigned exclusively to certain pods' containers (see
[section B.2 "The static CPU Manager policy" of WHAT-WHY-HOW.md](./WHAT-WHY-HOW.md#b2-the-static-cpu-manager-policy)). This has to be done on the systemd side.

The examples below assume kubelet's `reservedSystemCPUs: 0-9`, i.e. cores `0-9` are the
Housekeeping (HK) cores and `10-39` are the isolated ones. Adapt the core list to your node.

The settings are:

1. All slices are limited to the HK cores (`AllowedCPUs=0-9`), except `kubepods.slice`.
2. The same for the init (PID 1) process (`init.scope`).
3. `CPUAffinity=0-9` is set as the default for all service units.
4. Only if kubelet's CPU Manager settings change at the same time: kubelet's CPU Manager state is
   reset, so that kubelet starts after the reboot (see section 4).

The procedure finishes with a reboot (see section 5), so the `systemctl daemon-reload` /
`systemctl daemon-reexec` commands are left commented out in each step. Run them only to apply a
step without rebooting.

## 1. Limit all slices to the HK cores, except `kubepods.slice`

```sh
for s in system.slice user.slice machine.slice; do \
  mkdir -p /etc/systemd/system/$s.d; \
  printf '[Slice]\nAllowedCPUs=0-9\n' > /etc/systemd/system/$s.d/50-housekeeping.conf ;\
done
# Following command not needed if/when finishing with a node reboot (see section 5):
#
# $ systemctl daemon-reload
```

`kubepods.slice` is deliberately left out: kubelet manages the cpusets below it, and the cpuset-partition NRI plugin
needs the isolated cores to be available there.

`machine.slice` only has a cgroup while a VM or container is running in it, so it may be missing
from `/sys/fs/cgroup`. The drop-in is harmless until then.

## 2. Limit the init (PID 1) process to the HK cores

```sh
mkdir -p /etc/systemd/system/init.scope.d; \
  printf '[Scope]\nAllowedCPUs=0-9\n' > /etc/systemd/system/init.scope.d/50-housekeeping.conf
# Following command not needed if/when finishing with a node reboot (see section 5):
#
# $ systemctl daemon-reload
```

> **IMPORTANT:** `init.scope` is a scope unit, not a slice, so the section **must** be `[Scope]`.

## 3. Set `CPUAffinity=0-9` as the default for all service units

```sh
mkdir -p /etc/systemd/system.conf.d
printf '[Manager]\nCPUAffinity=0-9\n' > /etc/systemd/system.conf.d/50-cpuaffinity.conf
# Following command not needed if/when finishing with a node reboot (see section 5):
#
# $ systemctl daemon-reexec
```

This sets the CPU affinity of PID 1 and, by inheritance, of every process systemd starts, including
kubelet and containerd (in `system.slice`).

It does not confine pods to the HK cores: container processes in `kubepods.slice` don't keep this
affinity, they end up with the cpus of their own cgroup (e.g. `10-39` for a container in the shared
pool). The "Verifying" section below checks it.

## 4. Reset kubelet's CPU Manager state

The systemd settings above don't require this step. It is only needed when kubelet's CPU Manager
settings change in the same maintenance window: the policy (`cpuManagerPolicy`), its options
(`cpuManagerPolicyOptions`, e.g. enabling `strict-cpu-reservation`) or `reservedSystemCPUs`. kubelet
then refuses to start, because those settings no longer match the state saved in
`/var/lib/kubelet/cpu_manager_state`. In that case, remove that file before rebooting:

```sh
# Assuming the k8s cluster is based on SUSE/Rancher RKE2 distribution.
systemctl stop rke2-server   # or rke2-agent
rm /var/lib/kubelet/cpu_manager_state
```

## 5. Reboot

```sh
# Assuming an (immutable) SUSE Linux Micro 6.2 server
transactional-update grub.cfg   # OPTIONAL, only in case the kernel command line was edited (i.e., applied changes on "/etc/default/grub")

reboot
```

## Not covered here: the kernel command line

systemd only places the processes it starts. Kernel threads, IRQs and the timer tick never go
through its cpusets, so systemd alone doesn't isolate the cores. That is done with kernel arguments,
set separately (they are why step 5 may need `transactional-update grub.cfg`). For example, for the
cores above:

```text
isolcpus=nohz,managed_irq,10-39 nohz_full=10-39 rcu_nocbs=10-39 irqaffinity=0-9
```

Note there is no `domain` flag in `isolcpus` (see section B.3 of
[WHAT-WHY-HOW.md](./WHAT-WHY-HOW.md#b3-strict-cpu-reservation)): the cpuset-partition NRI plugin
removes the cores from load balancing per container instead.

## Verifying

```sh
# Slices and init.scope must be limited to the HK cores (machine.slice may not exist).
cat /sys/fs/cgroup/{system,user,machine}.slice/cpuset.cpus.effective 2>/dev/null   # 0-9
cat /sys/fs/cgroup/init.scope/cpuset.cpus.effective                                # 0-9
systemctl show init.scope -p AllowedCPUs                                           # AllowedCPUs=0-9
grep Cpus_allowed_list /proc/1/status                                              # 0-9

# kubepods.slice must NOT be limited: cpuset.cpus empty, effective = all cpus
# (minus the cpus of the partitions the plugin created, if any).
cat /sys/fs/cgroup/kubepods.slice/cpuset.cpus             # (empty)
cat /sys/fs/cgroup/kubepods.slice/cpuset.cpus.effective   # e.g. 0-39

# Container processes must not keep the 0-9 affinity: it must match their cgroup's cpus.
p=$(pgrep -x sleep | head -1)   # any process running in a pod
grep Cpus_allowed_list /proc/$p/status
cat /sys/fs/cgroup$(cut -d: -f3 /proc/$p/cgroup)/cpuset.cpus.effective

# No drop-in must have been ignored.
journalctl -b | grep -i "unknown section"
```
