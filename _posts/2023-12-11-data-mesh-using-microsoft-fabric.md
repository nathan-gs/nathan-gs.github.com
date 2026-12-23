---
layout: post
title: "Data Mesh using Microsoft Fabric at Cloud Scale Analytics '23"
description: "How Data Mesh maps onto Microsoft Fabric: domains, workspaces, capacities and OneLake shortcuts, and what Fabric domains do and don't cover."
categories: [presentations]
last_modified_at: 2026-12-23
tags:
  - Azure
  - Data Mesh
  - Microsoft Fabric
  - Big Data
  - Architecture
  - Knowledge & Data
---

**Data Mesh on Microsoft Fabric** comes down to three building blocks: domains to group data by business area, workspaces for the teams that own it, and OneLake shortcuts to share it without copying. At the Microsoft Cloud Scale Analytics '23 event I co-presented with [Ivana Pejeva](https://www.linkedin.com/in/ivana-pejeva) on how these fit together.

{% include slideshare code='rlWxPqh74EJc3j' aspect_ratio='16:9' %}

### About the presentation

This talk follows up on [Data Mesh in Azure](/presentations/2022/06/14/data-mesh-in-azure-at-customer-success-day/), where I explored the same ideas using landing zones and separate Azure services. The first part recaps the reasons for a Data Mesh, the second part maps it onto [Microsoft Fabric](https://www.microsoft.com/en-us/microsoft-fabric). We also included a demo of Fabric domains and an interactive whiteboarding session.

### The problem: a central team can't keep up

In many organisations IT needs to standardise, while the lines of business need to get their analytics done. The business has the subject matter experts, but the work lands with a shared service team that can't cope with the number of projects. Datasets sprawl as everyone finds their own way around the queue.

Data Mesh addresses this by moving ownership to the domains. Each domain treats its [data as a product](https://martinfowler.com/articles/data-monolith-to-mesh.html), an idea introduced by Zhamak Dehghani: easy to find, with a clear owner, agreed quality and access policies.

That creates a new question. If every domain runs its own data platform, who sets up and secures all of those?

### The argument: share the platform, not the ownership

Fabric is an all-in-one analytics service, from data integration and engineering to real-time analytics and Power BI, on top of a single storage layer called OneLake. The platform is shared, so a domain can focus on its data rather than on infrastructure.

| Data Mesh | Microsoft Fabric |
|---|---|
| Data domain | [Domain](https://learn.microsoft.com/en-us/fabric/governance/domains), a logical group of workspaces with its own admins |
| Domain team's environment | Workspaces, running on a Fabric capacity |
| Data product | Lakehouses, warehouses and Power BI datasets in those workspaces |
| Sharing between domains | OneLake shortcuts |
| Federated governance | Tenant settings delegated to domain level |

**Shortcuts** are the most interesting part. A shortcut is a symbolic link to data in another location. Marketing can use a table owned by Finance in its own lakehouse, without moving it, duplicating it or changing who owns it. Shortcuts can also point to existing Azure Data Lake Storage Gen2 accounts and Amazon S3 buckets, so the data you already have can take part in the mesh.

```mermaid
flowchart LR
    subgraph Finance
        FL[Lakehouse]
    end
    subgraph Marketing
        ML[Lakehouse] --> R[Power BI report]
    end
    S3[Existing data lake: ADLS Gen2 or S3]
    ML -.->|shortcut| FL
    ML -.->|shortcut| S3
```

### You don't have to start over

The slides show a hybrid setup, where an IT or shared services team keeps running the existing data lake with its raw, curated and published layers. The domains build on top of that in their own Fabric workspaces. Central engineering and domain ownership can exist side by side, which makes a gradual move realistic.

### Where the limits are

At the time of the talk, Fabric domains primarily organised data, letting consumers filter and find content by domain. They also supported federated governance, by delegating some tenant level settings so each business unit could set its own rules.

That's useful, but it isn't a Data Mesh by itself. No tool will decide where your domain boundaries are, who owns a data product or what quality its users can expect. Those are organisational choices, and the [Cloud Adoption Framework guidance on Data Mesh](https://learn.microsoft.com/en-us/azure/cloud-adoption-framework/scenarios/cloud-scale-analytics/architectures/what-is-data-mesh) is a good place to start on them.
