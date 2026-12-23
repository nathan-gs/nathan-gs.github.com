---
layout: post
title: "Dataminds Connect: The Synapse Keynote"
categories: [presentations]
tags:
 - Azure
 - Azure Synapse Analytics
 - Apache Spark
 - Knowledge & Data
 - Big Data
---

We (**[@WesleyBackelant](https://twitter.com/WesleyBackelant)** & I) were honored to do the Keynote at [Dataminds Connect](https://datamindsconnect.be/agenda/#sz-tab-44481). Since it was not the usual Keynote, we did a demo (no slides).

[Azure Synapse Analytics](https://azure.microsoft.com/en-us/services/synapse-analytics/) is still young: it was [announced in November 2019](https://azure.microsoft.com/en-us/blog/simply-unmatched-truly-limitless-announcing-azure-synapse-analytics/) as the next evolution of Azure SQL Data Warehouse, and the full workspace experience became [generally available in December 2020](https://azure.microsoft.com/en-us/blog/harness-analytical-and-predictive-power-with-azure-synapse-analytics/). So what are the big ideas behind it?

### One service for the data warehouse and the data lake
Traditionally the data warehouse and the big data platform are two separate worlds, with different tools, different teams and a lot of plumbing in between. Synapse brings data integration, enterprise data warehousing and big data analytics together in a single service. **Synapse Studio** is the shared workspace on top: data engineers build pipelines, data scientists work in notebooks, and analysts write SQL and build Power BI reports, all in the same place.

### Pick the engine that fits the job
Within the same workspace you can choose between:
- **Dedicated SQL pools**, provisioned capacity for predictable, demanding data warehouse workloads.
- **Serverless SQL pool**, to query files directly in the data lake using T-SQL, without any infrastructure to set up, paying for the data processed.
- **Apache Spark pools**, for data engineering and machine learning in Python, Scala, Spark SQL or .NET.

Because storage and compute are separated, these engines can work on the same data. A Parquet file written by Spark in Azure Data Lake Storage can be queried from serverless SQL right away, no need to load it somewhere else first.

### Analytics on operational data, without ETL
[Azure Synapse Link](https://azure.microsoft.com/en-us/blog/azure-analytics-clarity-in-an-instant/) is a cloud-native implementation of HTAP (Hybrid Transactional/Analytical Processing). With Azure Cosmos DB, the operational data is automatically synced to a column-oriented analytical store, which Spark and serverless SQL query directly. You get near real-time insights without building ETL pipelines, and without impacting the transactional workload.

### BI, machine learning and governance built in
Power BI is integrated in Synapse Studio, and models from Azure Machine Learning can be used for scoring inside the SQL engine, so the data doesn't have to move. For governance there is Azure Purview, which became [generally available just two weeks ago](https://azure.microsoft.com/en-us/blog/govern-your-data-wherever-it-resides-with-azure-purview/). Connected to a Synapse workspace, it lets you search the data catalog from within the Studio and captures lineage from your pipelines.

What ties all of this together is removing the silos, between tools, between data and especially between the people working with it.
