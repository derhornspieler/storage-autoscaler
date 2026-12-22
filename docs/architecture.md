# Architecture

The controller observes VolumeAutoscaler policies and matches PVCs within the policy namespace. It queries a Prometheus-compatible API for kubelet filesystem utilization. Thresholds, optional trend prediction, bounds, StorageClass capability, resize status and cooldown govern decisions. A successful optimistic-lock patch requests a higher PVC capacity and records a timestamp annotation. The API server, CSI resizer, CSI driver and kubelet handle actual expansion; the controller does not change PV capacity, PVC status or workload replicas.

```mermaid
flowchart TD
    Policy[VolumeAutoscaler policy] --> Reconciler[Reconciler]
    Metrics[Prometheus-compatible metrics] --> Reconciler
    Reconciler --> Checks{Expansion eligible?}
    Checks -->|No| Wait[Wait and observe]
    Checks -->|Yes| PVC[Patch PVC storage request]
    PVC --> CSI[CSI expansion]
    CSI --> FS[Filesystem capacity]
    FS --> Metrics
```

A policy is namespaced, but the default installation has cluster-scope read and PVC patch permissions. This is currently a trusted-admin controller, not a multi-tenant self-service security boundary. See the security policy for constraints.
