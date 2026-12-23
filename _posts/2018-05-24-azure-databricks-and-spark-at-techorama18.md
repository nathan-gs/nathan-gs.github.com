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

### Why Databricks on Azure?
- **Spark, without managing the cluster**: clusters are created in minutes, scale automatically and shut down when nobody is using them.
- **Collaborative notebooks**: data engineers and data scientists work in the same notebook, mixing Scala, Python, R and SQL.
- **Part of Azure**: it's a first-party service, with Azure Active Directory for access control, and connectors for Blob Storage, Data Lake Store, SQL Data Warehouse, Cosmos DB and Power BI.

### The demo: New York taxi rides
We used the [NYC Yellow Cab dataset](https://github.com/nathan-gs/azure-databricks-playground/tree/master/Taxi), with trips from 2009 till 2017, and went from raw files to a working model:

1. **Download** the monthly CSV files, using Spark to spread the downloads over all of the workers. Careful, it's an easy way to DDoS your own systems!
2. **Create a table** on top of the CSV files, so they can be queried using SQL.
3. **Convert to Parquet**, partitioned by year and month. A columnar format means Spark only has to read the columns and the partitions it needs.
4. **Explore** the data in SQL, from payment types to the most popular pickup locations.
5. **Train a model** to predict the tip: a random forest on features such as the hour, the day of the week, the distance and the fare.
6. **Apply the model** in a separate notebook, with widgets to fill in the details of your own ride.

The last two steps show what makes Spark so interesting: data preparation and machine learning in the same pipeline, on the same engine.
