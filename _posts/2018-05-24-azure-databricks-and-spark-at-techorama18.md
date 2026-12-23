---
layout: post
title: "Azure Databricks and Spark @ Techorama '18"
categories: [presentations]
tags:
- Apache Spark
- Databricks
- Machine Learning
- Azure
- Knowledge & Data
---

{% include slideshare code='zxYC7ZnL3R3Avi' aspect_ratio='16:9' %}

**[@WesleyBackelant](https://twitter.com/WesleyBackelant)** and I spoke, but mostly demoed [Azure Databricks](https://azure.microsoft.com/en-us/services/databricks/) and [Apache Spark](https://spark.apache.org). The source code is on [GitHub](https://github.com/nathan-gs/azure-databricks-playground).

Azure Databricks is brand new, it became [generally available in March](https://www.databricks.com/blog/2018/03/22/azure-databricks-industry-leading-analytics-platform-powered-by-apache-spark.html).

### Why Spark?
We started with a gentle introduction to Spark: started at UC Berkeley in 2010, donated to the Apache Software Foundation in 2013 and at version 2.0 since 2016. Its strength is that it's a _unified_ engine. Batch processing, interactive SQL, streaming, machine learning and graph processing all run on the same core, so a single application can combine them. And because it works in memory, it's considerably faster than Hadoop MapReduce.

### Why Databricks on Azure?
Databricks was founded by the creators of Spark. On Azure it's a **first-party service**, not a Marketplace offering or something hosted by a third party:
- **Azure Active Directory** for authentication, so there is no second set of users to maintain.
- **Direct access to your data** in Blob Storage and Data Lake Store, and connectors for SQL Data Warehouse, Cosmos DB and Kafka on HDInsight.
- **Power BI** for visualization.
- **One bill**, from Azure, without a separate Databricks account.

On top of the optimized runtime you get a collaborative workspace, where data engineers, data scientists and business analysts work together, and a job scheduler to bring the result to production.

### Which big data solution to pick?
Azure has several options, it's a trade-off between control and ease of use:

| Solution | What you get |
|---|---|
| Hadoop distribution from the Marketplace (HDP, CDH, MapR) | Any Hadoop technology, on clusters you manage yourself |
| Azure HDInsight | Managed clusters, optimized per workload |
| Azure Databricks | Frictionless and optimized Spark clusters |
| Azure Data Lake Analytics | Data engineering as a service, you only submit jobs |

All of them can work on top of the same storage, so you can start with one and add another later.

### The demo: New York taxi rides
We used 200GB of [NYC Yellow Cab data](https://github.com/nathan-gs/azure-databricks-playground/tree/master/Taxi), with trips from 2009 till 2017, and went from raw files to a working model:

1. **Mount** Azure Blob Storage on the Databricks cluster.
2. **Download** the monthly CSV files, using Spark to spread the downloads over all of the workers. Careful, it's an easy way to DDoS your own systems!
3. **Structure the CSVs in tables**, and suffer the usual data quality pain.
4. **Convert to Parquet**, partitioned by year and month. A columnar format means Spark only has to read the columns and the partitions it needs.
5. **Explore** the data in SQL, from payment types to the most popular pickup locations.
6. **Train a model** to predict the tip: a random forest on features such as the hour, the day of the week, the distance and the fare.
7. **Apply the model** in a separate notebook, with widgets to fill in the details of your own ride.

The last two steps show what makes Spark so interesting: data preparation and machine learning in the same pipeline, on the same engine.
