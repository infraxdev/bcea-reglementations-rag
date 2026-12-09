# DynamoDB tables for Phase 1 of docs/aws-architecture.md §6/§12 — these replace
# app/crawler/job_store.py's local job_metadata/*.json files and
# app/ingestion/progress.py's in-memory dict, so that /jobs and /ingest/{job_id}/progress
# are safe to serve from any API replica, not just the one that happened to run the job.
#
# Cheap to provision now even before the app-side worker/queue rework lands (Phase 0
# can simply not use these tables yet) — on-demand billing means an unused table costs
# nothing but the few bytes of its description.

resource "aws_dynamodb_table" "jobs" {
  name         = "bceao-rag-${var.environment}-jobs"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "job_id"

  attribute {
    name = "job_id"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }

  tags = var.tags
}

resource "aws_dynamodb_table" "job_progress" {
  name         = "bceao-rag-${var.environment}-job-progress"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "job_id"

  attribute {
    name = "job_id"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }

  tags = var.tags
}
