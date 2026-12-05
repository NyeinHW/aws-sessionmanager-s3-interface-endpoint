# =====================================================================
# PHASE 3 - Spoke 2 in Tokyo (ap-northeast-1)
# =====================================================================

variable "spoke2_region" {
  type    = string
  default = "ap-northeast-1"
}

variable "spoke2_vpc_cidr" {
  type    = string
  default = "172.16.0.0/16"
}

variable "spoke2_subnet_cidr" {
  type    = string
  default = "172.16.1.0/24"
}

variable "spoke2_instance_ip" {
  type    = string
  default = "172.16.1.201"
}

# Ubuntu 22.04 AMI in Tokyo (AMI IDs are different in every Region)
data "aws_ami" "ubuntu_tokyo" {
  provider    = aws.tokyo
  most_recent = true
  owners      = ["099720109477"]

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# ================= SPOKE 2 VPC (Tokyo) =================
resource "aws_vpc" "spoke2" {
  provider             = aws.tokyo
  cidr_block           = var.spoke2_vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${var.project}-spoke2-vpc"
  }
}

resource "aws_subnet" "spoke2" {
  provider                = aws.tokyo
  vpc_id                  = aws_vpc.spoke2.id
  cidr_block              = var.spoke2_subnet_cidr
  availability_zone       = "${var.spoke2_region}a"
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.project}-spoke2-subnet"
  }
}

# ================= INTER-REGION VPC PEERING =================
# Requester side - Singapore (default provider)
resource "aws_vpc_peering_connection" "hub_spoke2" {
  vpc_id      = aws_vpc.hub.id
  peer_vpc_id = aws_vpc.spoke2.id
  peer_region = var.spoke2_region
  auto_accept = false # cannot auto-accept across Regions

  tags = {
    Name = "${var.project}-hub-spoke2-peering"
  }
}

# Accepter side - Tokyo
resource "aws_vpc_peering_connection_accepter" "spoke2" {
  provider                  = aws.tokyo
  vpc_peering_connection_id = aws_vpc_peering_connection.hub_spoke2.id
  auto_accept               = true

  tags = {
    Name = "${var.project}-hub-spoke2-peering"
  }
}

# ================= SPOKE 2 ROUTE TABLE =================
resource "aws_route_table" "spoke2" {
  provider = aws.tokyo
  vpc_id   = aws_vpc.spoke2.id

  route {
    cidr_block                = var.hub_vpc_cidr
    vpc_peering_connection_id = aws_vpc_peering_connection_accepter.spoke2.id
  }

  tags = {
    Name = "${var.project}-spoke2-rt"
  }
}

resource "aws_route_table_association" "spoke2" {
  provider       = aws.tokyo
  subnet_id      = aws_subnet.spoke2.id
  route_table_id = aws_route_table.spoke2.id
}

# ================= SECURITY GROUPS =================
# Hub endpoints: allow HTTPS from Tokyo
resource "aws_vpc_security_group_ingress_rule" "vpce_from_spoke2" {
  security_group_id = aws_security_group.vpce.id
  cidr_ipv4         = "${var.spoke2_instance_ip}/32"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "HTTPS from spoke2 (Tokyo)"
}

# Spoke 2 instance: outbound HTTPS to the hub only
resource "aws_security_group" "spoke2_ec2" {
  provider    = aws.tokyo
  name        = "${var.project}-spoke2-ec2-sg"
  description = "No inbound. Outbound HTTPS to the hub VPC only."
  vpc_id      = aws_vpc.spoke2.id

  tags = {
    Name = "${var.project}-spoke2-ec2-sg"
  }
}

resource "aws_vpc_security_group_egress_rule" "spoke2_to_hub" {
  provider          = aws.tokyo
  security_group_id = aws_security_group.spoke2_ec2.id
  for_each          = toset(local.hub_endpoint_cidrs)
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "HTTPS to the hub VPC endpoints"
}

# ================= DNS - associate all enabled zones with Tokyo =================
locals {
  all_endpoint_zone_ids = merge(
    { for k, z in aws_route53_zone.endpoint : k => z.zone_id },
    { s3 = aws_route53_zone.s3.zone_id }
  )
}

resource "aws_route53_zone_association" "spoke2" {
  for_each = local.all_endpoint_zone_ids

  zone_id    = each.value
  vpc_id     = aws_vpc.spoke2.id
  vpc_region = var.spoke2_region # the VPC is in a different Region from the hub
}

# ================= SSM HYBRID ACTIVATION (in Singapore) =================
resource "aws_iam_role" "ssm_hybrid" {
  name = "${var.project}-ssm-hybrid-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "ssm.amazonaws.com"
        }
        Action = "sts:AssumeRole"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "ssm_hybrid_core" {
  role       = aws_iam_role.ssm_hybrid.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Dedicated one-use activation for each hybrid node.
resource "aws_ssm_activation" "spoke2" {
  name               = "${var.project}-tokyo-activation"
  description        = "One-use activation for Tokyo"
  iam_role           = aws_iam_role.ssm_hybrid.name
  registration_limit = 1
  depends_on         = [aws_iam_role_policy_attachment.ssm_hybrid_core]
}

# ================= SPOKE 2 INSTANCE (Tokyo) =================
resource "aws_instance" "spoke2" {
  provider                    = aws.tokyo
  ami                         = data.aws_ami.ubuntu_tokyo.id
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.spoke2.id
  private_ip                  = var.spoke2_instance_ip
  vpc_security_group_ids      = [aws_security_group.spoke2_ec2.id]
  associate_public_ip_address = false
  # No IAM instance profile on purpose: the agent uses the hybrid activation instead

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }
  user_data = templatefile("${path.module}/templates/register.sh.tftpl", {
    activation_code = aws_ssm_activation.spoke2.activation_code
    activation_id   = aws_ssm_activation.spoke2.id
    region          = var.region
  })
  user_data_replace_on_change = true

  tags = {
    Name = "${var.project}-private-instance02"
  }

  depends_on = [
    aws_route_table_association.spoke2,
    aws_route_table.hub,
    aws_route53_zone_association.spoke2,
    aws_vpc_security_group_ingress_rule.vpce_from_spoke2,
    aws_vpc_security_group_egress_rule.spoke2_to_hub,
    aws_route53_record.endpoint,
    aws_route_table_association.hub,
    aws_route_table_association.hub_secondary,
  ]
}

# ================= PHASE 3 OUTPUTS =================
output "spoke2_vpc_id" {
  value = aws_vpc.spoke2.id
}

output "spoke2_peering_id" {
  value = aws_vpc_peering_connection.hub_spoke2.id
}

output "spoke2_instance_id" {
  value = aws_instance.spoke2.id
}

output "find_hybrid_nodes" {
  value = "aws ssm describe-instance-information --region ${var.region} --filters Key=ResourceType,Values=ManagedInstance"
}

