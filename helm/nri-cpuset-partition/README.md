# nri-cpuset-partition Helm Chart

This Helm chart deploys the [nri-cpuset-partition](https://github.com/suse-edge/nri-cpuset-partition)
NRI plugin as a DaemonSet, and provides an easy way to install, configure and manage its lifecycle.

## nri-cpuset-partition

nri-cpuset-partition is an [NRI](https://github.com/containerd/nri) plugin that converts the cgroup (v2) of a
Kubernetes-orchestrated container, which has been granted exclusive access to specific CPUs by the kubelet's CPU
Manager `static` policy, into a **cpuset remote partition**. On the way, it hands the exclusive cpu reservation
down from `kubepods.slice` to the pod's cgroup, which the kernel requires before accepting the partition.

nri-cpuset-partition features:

- Removes the exclusive cpus of a container from the kernel's SMP load balancing domain, dynamically and only for
  the containers that ask for it (the equivalent of `isolcpus=domain` for those cores only).
- Opt-in per pod or per container through annotations:
  - `cpuset-partition.suse.com/pod: <member|root|isolated>`
  - `cpuset-partition.suse.com/container.<container_name>: <member|root|isolated>`
- Optional node-wide default for Guaranteed pods that carry no annotation at all.
- Rebuilds its view from the current state of the node on every (re)connection to the container runtime, so
  plugin restarts, crashes and containerd restarts do not disturb running workloads, and stale reservations or
  partitions are cleaned up.
- Periodically repairs the partitions that kubelet knocked out (e.g. by rewriting `cpuset.cpus`).
- Dry-run mode, which logs every cgroup write instead of performing it.

For the technical details of how the plugin works, see the
[plugin documentation](https://github.com/suse-edge/nri-cpuset-partition/blob/main/README.md).

## QuickStart

### Prerequisites

- Kubernetes v1.33+
- Helm v3 or newer (Helm v4 included)
- On every target node:
  - cgroup v2 (unified hierarchy) and kernel **6.7 or newer** (`cpuset.cpus.exclusive` support).
  - containerd 2.x with NRI enabled (the default from 2.0), socket at `/var/run/nri/nri.sock`.
  - Kubelet with `cpuManagerPolicy: static` and a non-zero CPU reservation (`reservedSystemCPUs`, or
    `kubeReserved`/`systemReserved` cpu).
  - Kubelet with the `systemd` cgroup driver (the RKE2 default on systemd hosts). The `cgroupfs` driver is
    supported by the code but untested; set `configParameters.nriCpusetPartitionPlugin.kubepodsCgroup` to
    `kubepods` if you use it.

### Install Helm

Helm provides an install script to copy helm binary to your system:
```
$ curl -fsSL -o get_helm.sh https://raw.githubusercontent.com/helm/helm/master/scripts/get-helm-4
$ chmod +x get_helm.sh
$ ./get_helm.sh
```

For additional information and methods for installing Helm, refer to the official [helm website](https://helm.sh/)

### Deploy nri-cpuset-partition

The DaemonSet runs a **privileged** container that mounts `/sys/fs/cgroup` and `/var/run/nri` from the host. If
[Pod Security Admission](https://kubernetes.io/docs/concepts/security/pod-security-admission/) is enabled (for
example on RKE2 with the `cis` profile), the namespace requires a security level of 'privileged':
```
$ kubectl create namespace nri-cpuset-partition-system
$ kubectl label ns nri-cpuset-partition-system pod-security.kubernetes.io/enforce=privileged
```

**Start with `dryRunMode`.** It logs every cgroup write the plugin would make without performing any, which is
enough to confirm that it sees the right containers and computes the right cpu sets on a given node:
```
$ helm install nri-cpuset-partition %%CHART_REPO%%/%%CHART_PREFIX%%nri-cpuset-partition \
    --version <chart-version> \
    -n nri-cpuset-partition-system --create-namespace \
    --set configParameters.nriCpusetPartitionPlugin.dryRunMode=true
    

# View deployed resources
$ kubectl -n nri-cpuset-partition-system get pods

# Check what would be written
$ kubectl -n nri-cpuset-partition-system logs -l app.kubernetes.io/name=nri-cpuset-partition | grep 'DRY RUN'
```

Once satisfied, enable it for real:
```
$ helm upgrade nri-cpuset-partition %%CHART_REPO%%/%%CHART_PREFIX%%nri-cpuset-partition \
    --version <chart-version> \
    -n nri-cpuset-partition-system  --create-namespace \
    --reuse-values \
    --set configParameters.nriCpusetPartitionPlugin.dryRunMode=false
```

Then request a partition from a Guaranteed QoS pod whose container asks for an integer number of cpus:
```yaml
metadata:
  annotations:
    cpuset-partition.suse.com/pod: isolated                        # pod-wide
    cpuset-partition.suse.com/container.<container_name>: root     # container-scoped, wins over the pod-wide value
```

The annotation is ignored unless the CPU Manager actually gave the container exclusive cpus.

**Note**

The plugin only sees the containers created while it is connected to NRI. A pod that starts while the plugin is
down runs without its partition until the plugin comes back. Deploy the plugin before the workloads that depend on
it.

## Chart parameters

In order to tailor the deployment of the plugin to your cluster needs, the following Chart parameters are
available.

The values are checked against the chart's `values.schema.json` before anything is rendered: `helm install`,
`helm upgrade`, `helm template` and `helm lint` reject a misspelled key, a wrong type (e.g. `dryRunMode: "yes"`)
or a value out of range (e.g. `pluginIndex: 100`), naming the offending value.

| Name | Type | Default | description |
| ---- | ---- | ------- | ----------- |
| `imagePullSecrets` | list | `[]` | An optional list of references to secrets to use for pulling the plugin image |
| `nameOverride` | string | `""` | Override of the chart name used in resource names and labels |
| `fullnameOverride` | string | `""` | Override of the full resource name |
| `prioritySettings.nriCpusetPartitionPlugin.priorityClassName` | string | `system-node-critical` | Priority class of the plugin pods. It keeps the plugin from being evicted or preempted once running, but does not make it start before other workloads |
| `nodeSelectors.nriCpusetPartitionPlugin` | map[string]string | unset | Optional node selector, to restrict the rollout to the nodes where cpu isolation is configured (label them first). Unset runs the plugin on every node |
| `tolerations.nriCpusetPartitionPlugin` | list | `[{"operator":"Exists"}]` | Tolerations of the plugin pods. By default it tolerates every taint |

### Plugin parameters

These parameters live under `configParameters.nriCpusetPartitionPlugin` and map to the plugin's command-line flags.

| Name | Type | Default | description |
| ---- | ---- | ------- | ----------- |
| `pluginName` | string | `cpuset-partition` | Name the plugin registers with in NRI (`--plugin-name`) |
| `pluginIndex` | int | `50` | NRI plugin index, which decides the order of plugins (`--plugin-index`). Must be between 0 and 99; the chart renders it with exactly two digits, as containerd rejects anything else at registration. Leave room below for plugins that have to adjust resources before this one reads them |
| `resyncPeriod` | string | `10s` | How often to check that the partitions are still in place and repair them (`--resync-period`). Kubelet's CPU Manager rewrites `cpuset.cpus` and invalidates partitions, so do not disable it (`0`) |
| `logLevel` | string | `info` | `debug`, `info`, `warn` or `error` (`--log-level`). At `debug`, every container event and every cgroup write is logged |
| `partitionValueForNonAnnotatedPod` | string | `member` | `cpuset.cpus.partition` value (`member`, `root` or `isolated`) for the containers given exclusive cpus by the CPU Manager in pods that carry no `cpuset-partition.suse.com` annotation at all (`--partition-value-for-non-annotated-pod`). `member` leaves them alone and keeps the plugin strictly opt-in. Never used for a pod with any such annotation. The chart fails to render for any other value |
| `kubepodsCgroup` | string | `kubepods.slice` | Name of kubelet's pod cgroup tree below `/sys/fs/cgroup`, which depends on kubelet's cgroup driver: `kubepods.slice` with the systemd driver, `kubepods` with the cgroupfs driver (`--kubepods-cgroup`). Only used at startup, to clean up the reservations and partitions a previous run left behind; the plugin warns if it is wrong |
| `dryRunMode` | bool | `false` | Log every cgroup write as `DRY RUN: would write` instead of performing it (`--dry-run`) |

**Warning**

Use `partitionValueForNonAnnotatedPod: isolated` with care. It reaches **every** non-annotated Guaranteed pod with
containers asking for an integer amount of cpus, including infrastructure manifests you did not write. A workload
that does not pin its own threads piles them all onto one core inside an isolated partition. `root` keeps load
balancing within the partition and is the safer node-wide value.

### Partition values

| Value | Effect |
| ----- | ------ |
| `member` | Default. The cgroup shares its parent's scheduling domain; nothing happens |
| `root` | The cpu cores get their own scheduling domain, load balancing stays on |
| `isolated` | Like `root`, and load balancing inside the partition is turned off |

### Images parameters

| Name | Default | description |
| ---- | ------- | ----------- |
| `images.nriCpusetPartitionPlugin.repository` | `%%IMG_REPO%%/%%IMG_PREFIX%%nri-cpuset-partition` | Plugin image repository |
| `images.nriCpusetPartitionPlugin.tag` | `""` | Plugin image tag. Empty uses the chart's `appVersion` |
| `images.nriCpusetPartitionPlugin.pullPolicy` | `IfNotPresent` | Plugin image pull policy |

### Resources parameters

| Name | Default | description |
| ---- | ------- | ----------- |
| `resources.nriCpusetPartitionPlugin.requests.cpu` | `50m` | CPU request of the plugin container |
| `resources.nriCpusetPartitionPlugin.requests.memory` | `64Mi` | Memory request of the plugin container |
| `resources.nriCpusetPartitionPlugin.limits.memory` | `128Mi` | Memory limit of the plugin container |

**Note**

The plugin runs in the kubelet's shared cpu pool, which is where Burstable and BestEffort pods run. Every cpu an
isolated partition claims leaves that pool, so keep at least one core of the shared pool unpartitioned, otherwise
the plugin itself is left with no cpus.

## Verifying

On the node:
```
# What the plugin reserved and created
$ find /sys/fs/cgroup/kubepods.slice -name 'cpuset.cpus.*' \
    -exec sh -c 'for f; do printf "\n== %s\n" "${f#/sys/fs/cgroup/}"; cat "$f"; done' sh {} +

# The isolated cpus must have disappeared from the root cgroup
$ cat /sys/fs/cgroup/cpuset.cpus.effective
```
