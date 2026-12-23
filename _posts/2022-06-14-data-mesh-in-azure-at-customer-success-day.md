---
layout: post
title: "Data Mesh in Azure: architecture, domains and data products"
description: "How to build a Data Mesh in Azure: data domains, data products and landing zones using Cloud-scale Analytics, with a reference architecture for a small company."
categories: [presentations]
last_modified_at: 2026-12-23
tags:
  - Azure
  - Data Mesh
  - Domain Driven Design
  - Big Data
  - Knowledge & Data
  - Architecture
---

A **Data Mesh in Azure** gives each business domain its own landing zone to build and share data products, while a central management zone takes care of governance. That was the core of the session we presented during Microsoft Belgium & Luxembourg's Customer Success Day in June 2022, using Microsoft's Cloud-scale Analytics framework.

{% include slideshare code='3h4t3jk71URu4Y' aspect_ratio='16:9' %}

### About the presentation

The talk starts from what we heard from customers: they wanted robust governance and lower data engineering costs, but were stuck with data silos and disparate systems. The first half covers why centralised data platforms struggle and what Data Mesh proposes instead. The second half makes it concrete on Azure.

### The problem: centralisation as the default answer

You can't escape data integration. Every application has a database designed for its own needs, so moving data between two applications always involves a transformation, whether that is ETL or ELT, batch or real-time.

The usual answer is to centralise: one team, one platform, one ETL framework, one canonical model. In a large organisation that central team becomes the bottleneck. It sits between the people who produce the data and the people who use it, without the business knowledge of either. Ownership becomes technical rather than about the data itself, and small changes become risky because nobody can see all the dependencies.

### The argument: domains own their data

Data Mesh is a decentralised socio-technical approach to managing data, designed to work with organisational complexity and continuous growth. Zhamak Dehghani introduced it in [How to Move Beyond a Monolithic Data Lake to a Distributed Data Mesh](https://martinfowler.com/articles/data-monolith-to-mesh.html).

It builds on **Domain Driven Design (DDD)**. In DDD, a bounded context is the boundary within which a specific domain model applies. Data Mesh adds data ownership to that boundary: the team responsible for the domain is also responsible for its data, and decides how it is used and shared.

What a domain shares is a **data product**. Data is no longer a side effect of an application, but something with an owner, users and a quality level. A data product should be discoverable in a central catalog, have monitored service levels, use open standards and come with clear access policies.

Some considerations from the field on finding your domains:
- Map them organically, while onboarding data providers and consumers, and use your business capabilities as a reference.
- Isolate domains, and let them communicate through data products such as APIs or events.
- Document a shared, ubiquitous language.
- Set boundaries for both business and technical granularity.

### Data Mesh architecture on Azure

Cloud-scale Analytics translates this into two types of landing zones:

- The **data management landing zone** holds what is shared: governance, the data catalog, policies and automation.
- A **data landing zone** is the environment for one or more domains, rolled out from templates so that security, networking and monitoring are already in place. Inside it, *data integrations* ingest source data without transforming it, apart from quality and type checks, and *data products* combine those integrations, or other data products, to serve a business need.

```mermaid
flowchart TB
    M[Data management landing zone: governance, catalog, policies]
    subgraph F[Finance landing zone]
        FI[Data integrations] --> FP[Data products]
    end
    subgraph O[Operations landing zone]
        OI[Data integrations] --> OP[Data products]
    end
    M -.-> F
    M -.-> O
    FP --> OP
```

You don't need a big organisation to start. The reference architecture for a small company in the slides uses a *single* data landing zone: Event Hubs and Data Factory for integration, Data Lake Storage Gen2 for the read-optimised domain data, and Synapse Analytics and Databricks as shared services. The data product teams work on top of those, and Purview provides the governance.

### What about the existing data warehouse?

It doesn't have to go. It moves from the be-all and end-all to *yet another data product in your mesh*. One team can own it as a single data product, or it can serve as a wrapper around several data products owned by different teams. It can consume from other data products, and they can consume from it.

The last part of the talk extends the same idea across organisations, with domains in different companies sharing data products directly.

For a later take on the same problem, see [Data Mesh using Microsoft Fabric](/presentations/2023/12/11/data-mesh-using-microsoft-fabric/).
