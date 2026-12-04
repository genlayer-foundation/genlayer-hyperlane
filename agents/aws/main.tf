# AWS side of a Hyperlane validator (and optionally a relayer) for GenLayer Chain.
#
# Creates: a secp256k1 KMS signing key per agent, a public-read S3 bucket for the validator's
# signed checkpoints, and an IAM role per agent that may sign with its own key (and, for the
# validator, write checkpoints). Attach the roles to whatever runs the agent image: an ECS task
# (see ecs-task-validator.json), an EC2 instance profile, or EKS IRSA.
#
# Pattern taken from a production GenLayer Chain validator. Read-only checks before apply:
#   terraform init && terraform plan

terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 5.0" }
  }
}

provider "aws" {
  region = var.region
}

variable "region" {
  type = string
}

variable "name_prefix" {
  description = "Prefix for KMS aliases, roles and the bucket, e.g. myorg-genlayer"
  type        = string
}

variable "checkpoint_bucket" {
  description = "Public bucket for signed checkpoints. Announced on chain: never rename after the validator announced."
  type        = string
}

variable "agents" {
  description = "Agents to create keys and roles for"
  type        = set(string)
  default     = ["validator", "relayer"]
}

variable "role_trust_service" {
  description = "Service principal that assumes the agent roles (ecs-tasks.amazonaws.com or ec2.amazonaws.com)"
  type        = string
  default     = "ecs-tasks.amazonaws.com"
}

data "aws_caller_identity" "current" {}

resource "aws_kms_key" "agent" {
  for_each                 = var.agents
  description              = "Hyperlane ${each.key} signing key (GenLayer Chain)"
  customer_master_key_spec = "ECC_SECG_P256K1"
  key_usage                = "SIGN_VERIFY"
  deletion_window_in_days  = 30

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AccountAdministration"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        # The key's signature is the validator's on-chain identity: only its role may sign.
        Sid       = "OnlyTheAgentSigns"
        Effect    = "Deny"
        Principal = { AWS = "*" }
        Action    = ["kms:Sign"]
        Resource  = "*"
        Condition = {
          ArnNotEquals = {
            "aws:PrincipalArn" = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.name_prefix}-hyperlane-${each.key}"
          }
        }
      },
    ]
  })

  # A validator's address sits in ISMs on other chains; replacing the key changes the validator set.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_kms_alias" "agent" {
  for_each      = var.agents
  name          = "alias/${var.name_prefix}/hyperlane-${each.key}"
  target_key_id = aws_kms_key.agent[each.key].key_id
}

resource "aws_s3_bucket" "checkpoints" {
  bucket = var.checkpoint_bucket
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_ownership_controls" "checkpoints" {
  bucket = aws_s3_bucket.checkpoints.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "checkpoints" {
  bucket                  = aws_s3_bucket.checkpoints.id
  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = false
  restrict_public_buckets = false
}

resource "aws_s3_bucket_server_side_encryption_configuration" "checkpoints" {
  bucket = aws_s3_bucket.checkpoints.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3: anonymous relayers cannot use a KMS key
    }
  }
}

# Relayers read checkpoints anonymously.
resource "aws_s3_bucket_policy" "checkpoints" {
  bucket = aws_s3_bucket.checkpoints.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "PublicRead", Effect = "Allow", Principal = "*", Action = "s3:GetObject", Resource = "${aws_s3_bucket.checkpoints.arn}/*" },
      { Sid = "PublicList", Effect = "Allow", Principal = "*", Action = "s3:ListBucket", Resource = aws_s3_bucket.checkpoints.arn },
    ]
  })
  depends_on = [aws_s3_bucket_public_access_block.checkpoints]
}

resource "aws_iam_role" "agent" {
  for_each = var.agents
  name     = "${var.name_prefix}-hyperlane-${each.key}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = var.role_trust_service }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "agent" {
  for_each = var.agents
  name     = "hyperlane-${each.key}"
  role     = aws_iam_role.agent[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{ Sid = "SignWithOwnKey", Effect = "Allow", Action = ["kms:GetPublicKey", "kms:Sign"], Resource = aws_kms_key.agent[each.key].arn }],
      each.key == "validator" ? [
        { Sid = "WriteCheckpoints", Effect = "Allow", Action = ["s3:PutObject", "s3:GetObject", "s3:DeleteObject"], Resource = "${aws_s3_bucket.checkpoints.arn}/*" },
        { Sid = "ListCheckpoints", Effect = "Allow", Action = ["s3:ListBucket"], Resource = aws_s3_bucket.checkpoints.arn },
      ] : []
    )
  })
}

output "hyperlane" {
  description = "Values for agents/.env. No secrets: keys stay in KMS."
  value = {
    region          = var.region
    kms_aliases     = { for k, a in aws_kms_alias.agent : k => a.name }
    role_arns       = { for k, r in aws_iam_role.agent : k => r.arn }
    bucket          = aws_s3_bucket.checkpoints.bucket
    storage_location = "s3://${aws_s3_bucket.checkpoints.bucket}/${var.region}/<CHECKPOINT_FOLDER>"
  }
}
