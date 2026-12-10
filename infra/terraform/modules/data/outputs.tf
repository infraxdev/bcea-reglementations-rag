output "jobs_table_name" {
  value = aws_dynamodb_table.jobs.name
}

output "jobs_table_arn" {
  value = aws_dynamodb_table.jobs.arn
}

output "job_progress_table_name" {
  value = aws_dynamodb_table.job_progress.name
}

output "job_progress_table_arn" {
  value = aws_dynamodb_table.job_progress.arn
}
