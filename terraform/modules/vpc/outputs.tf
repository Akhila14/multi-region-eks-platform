output "vpc_id" {
  description = "ID of the VPC"
  value       = aws_vpc.this.id
}

output "vpc_cidr_block" {
  description = "CIDR block of the VPC"
  value       = aws_vpc.this.cidr_block
}

output "public_subnet_ids" {
  description = "List of public subnet IDs"
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "List of private subnet IDs (used for EKS nodes)"
  value       = aws_subnet.private[*].id
}

output "intra_subnet_ids" {
  description = "List of intra (database) subnet IDs"
  value       = aws_subnet.intra[*].id
}

output "nat_gateway_ids" {
  description = "List of NAT Gateway IDs"
  value       = aws_nat_gateway.this[*].id
}

output "flow_log_bucket_arn" {
  description = "ARN of the S3 bucket receiving VPC Flow Logs"
  value       = aws_s3_bucket.flow_logs.arn
}

output "tgw_attachment_id" {
  description = "Transit Gateway VPC Attachment ID (empty if TGW not used)"
  value       = length(aws_ec2_transit_gateway_vpc_attachment.this) > 0 ? aws_ec2_transit_gateway_vpc_attachment.this[0].id : null
}
