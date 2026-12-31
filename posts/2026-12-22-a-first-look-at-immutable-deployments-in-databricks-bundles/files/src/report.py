# Databricks notebook source
import time

print("The run started with version 1 of the notebook")
time.sleep(240)

# COMMAND ----------

from message import VERSION  # imported four minutes into the run

dbutils.notebook.exit(f"notebook version 1, helper version {VERSION}")
