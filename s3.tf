# =====================================================================
# PHASE 2 - Amazon S3 through the centralized hub
# =====================================================================

data "aws_caller_identity" "current" {}

# ================= S3 INTERFACE VPC ENDPOINT (hub) =================
resource "aws_vpc_endpoint" "s3" {
  vpc_id              = aws_vpc.hub.id
  service_name        = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type   = "Interface" # NOT Gateway - gateway endpoints do not work across VPC peering
  subnet_ids          = local.hub_endpoint_subnet_ids
  security_group_ids  = [aws_security_group.vpce.id]
  private_dns_enabled = false

  tags = {
    Name = "${var.project}-hub-vpce-s3"
  }
}

locals {
  # The S3 endpoint DNS name starts with "*." - remove it for the alias target
  s3_endpoint_dns     = replace(aws_vpc_endpoint.s3.dns_entry[0].dns_name, "*.", "")
  s3_endpoint_zone_id = aws_vpc_endpoint.s3.dns_entry[0].hosted_zone_id
}

# ================= ROUTE 53 PRIVATE HOSTED ZONE FOR S3 =================
resource "aws_route53_zone" "s3" {
  name    = "s3.${var.region}.amazonaws.com"
  comment = "Centralized interface VPC endpoint for Amazon S3"

  vpc {
    vpc_id = aws_vpc.hub.id
  }

  lifecycle {
    ignore_changes = [vpc]
  }

  tags = {
    Name = "${var.project}-phz-s3"
  }
}

resource "aws_route53_zone_association" "s3_spoke1" {
  zone_id = aws_route53_zone.s3.zone_id
  vpc_id  = aws_vpc.spoke1.id
}

# Record 1 - zone apex: s3.ap-southeast-1.amazonaws.com (path-style URLs)
resource "aws_route53_record" "s3_apex" {
  zone_id = aws_route53_zone.s3.zone_id
  name    = "s3.${var.region}.amazonaws.com"
  type    = "A"

  alias {
    name                   = local.s3_endpoint_dns
    zone_id                = local.s3_endpoint_zone_id
    evaluate_target_health = false
  }
}

# Record 2 - wildcard: <bucket>.s3.ap-southeast-1.amazonaws.com (virtual-hosted URLs)
resource "aws_route53_record" "s3_wildcard" {
  zone_id = aws_route53_zone.s3.zone_id
  name    = "*.s3.${var.region}.amazonaws.com"
  type    = "A"

  alias {
    name                   = local.s3_endpoint_dns
    zone_id                = local.s3_endpoint_zone_id
    evaluate_target_health = false
  }
}

# ================= TEST BUCKET + hellocloud.txt =================
resource "aws_s3_bucket" "hellocloud" {
  bucket        = "${var.project}-hellocloud-${data.aws_caller_identity.current.account_id}"
  force_destroy = var.allow_bucket_force_destroy

  tags = {
    Name = "${var.project}-hellocloud"
  }
}

resource "aws_s3_bucket_public_access_block" "hellocloud" {
  bucket                  = aws_s3_bucket.hellocloud.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "hellocloud" {
  bucket = aws_s3_bucket.hellocloud.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_policy" "hellocloud" {
  bucket = aws_s3_bucket.hellocloud.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.hellocloud.arn, "${aws_s3_bucket.hellocloud.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.hellocloud]
}

resource "aws_s3_object" "hellocloud" {
  bucket       = aws_s3_bucket.hellocloud.id
  key          = "hellocloud.txt"
  content      = "Hello Cloud from Nyein Hsu Wai! Downloaded through the centralized Amazon S3 interface VPC endpoint in the hub VPC - no internet.\n"
  content_type = "text/plain"
}

# ================= PHASE 2 OUTPUTS =================
output "hub_s3_endpoint_id" {
  value = aws_vpc_endpoint.s3.id
}

output "hub_s3_endpoint_dns" {
  value = aws_vpc_endpoint.s3.dns_entry[0].dns_name
}

output "hellocloud_bucket" {
  value = aws_s3_bucket.hellocloud.id
}

output "presign_command" {
  value = "aws s3 presign s3://${aws_s3_bucket.hellocloud.id}/hellocloud.txt --region ${var.region} --expires-in 900"
}

