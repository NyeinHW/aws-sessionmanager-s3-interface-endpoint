# =====================================================================
# PHASE 4 - Spoke 3 in Ireland (eu-west-1)
# =====================================================================

variable "spoke3_region" {
  type    = string
  default = "eu-west-1"
}

variable "spoke3_vpc_cidr" {
  type    = string
  default = "192.168.0.0/16"
}

variable "spoke3_subnet_cidr" {
  type    = string
  default = "192.168.1.0/24"
}

variable "spoke3_instance_ip" {
  type    = string
  default = "192.168.1.201"
}

# Ubuntu 22.04 AMI in Ireland (AMI IDs are different in every Region)
data "aws_ami" "ubuntu_ireland" {
  provider    = aws.ireland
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

# ================= SPOKE 3 VPC (Ireland) =================
resource "aws_vpc" "spoke3" {
  provider             = aws.ireland
  cidr_block           = var.spoke3_vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${var.project}-spoke3-vpc"
  }
}

resource "aws_subnet" "spoke3" {
  provider                = aws.ireland
  vpc_id                  = aws_vpc.spoke3.id
  cidr_block              = var.spoke3_subnet_cidr
  availability_zone       = "${var.spoke3_region}a"
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.project}-spoke3-subnet"
  }
}

# ================= INTER-REGION VPC PEERING =================
# Requester side - Singapore (default provider)
resource "aws_vpc_peering_connection" "hub_spoke3" {
  vpc_id      = aws_vpc.hub.id
  peer_vpc_id = aws_vpc.spoke3.id
  peer_region = var.spoke3_region
  auto_accept = false # cannot auto-accept across Regions

  tags = {
    Name = "${var.project}-hub-spoke3-peering"
  }
}

# Accepter side - Ireland
resource "aws_vpc_peering_connection_accepter" "spoke3" {
  provider                  = aws.ireland
  vpc_peering_connection_id = aws_vpc_peering_connection.hub_spoke3.id
  auto_accept               = true

  tags = {
    Name = "${var.project}-hub-spoke3-peering"
  }
}

# ================= SPOKE 3 ROUTE TABLE =================
resource "aws_route_table" "spoke3" {
  provider = aws.ireland
  vpc_id   = aws_vpc.spoke3.id

  route {
    cidr_block                = var.hub_vpc_cidr
    vpc_peering_connection_id = aws_vpc_peering_connection_accepter.spoke3.id
  }

  tags = {
    Name = "${var.project}-spoke3-rt"
  }
}

resource "aws_route_table_association" "spoke3" {
  provider       = aws.ireland
  subnet_id      = aws_subnet.spoke3.id
  route_table_id = aws_route_table.spoke3.id
}

# ================= SECURITY GROUPS =================
# Hub endpoints: allow HTTPS from Ireland
resource "aws_vpc_security_group_ingress_rule" "vpce_from_spoke3" {
  security_group_id = aws_security_group.vpce.id
  cidr_ipv4         = "${var.spoke3_instance_ip}/32"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "HTTPS from spoke3 (Ireland)"
}

# Spoke 3 instance: outbound HTTPS to the hub only
resource "aws_security_group" "spoke3_ec2" {
  provider    = aws.ireland
  name        = "${var.project}-spoke3-ec2-sg"
  description = "No inbound. Outbound HTTPS to the hub VPC only."
  vpc_id      = aws_vpc.spoke3.id

  tags = {
    Name = "${var.project}-spoke3-ec2-sg"
  }
}

resource "aws_vpc_security_group_egress_rule" "spoke3_to_hub" {
  provider          = aws.ireland
  security_group_id = aws_security_group.spoke3_ec2.id
  for_each          = toset(local.hub_endpoint_cidrs)
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "HTTPS to the hub VPC endpoints"
}

# ================= DNS - associate all enabled zones with Ireland =================
resource "aws_route53_zone_association" "spoke3" {
  for_each = local.all_endpoint_zone_ids

  zone_id    = each.value
  vpc_id     = aws_vpc.spoke3.id
  vpc_region = var.spoke3_region # the VPC is in a different Region from the hub
}

resource "aws_ssm_activation" "spoke3" {
  name               = "${var.project}-ireland-activation"
  description        = "One-use activation for Ireland"
  iam_role           = aws_iam_role.ssm_hybrid.name
  registration_limit = 1
  depends_on         = [aws_iam_role_policy_attachment.ssm_hybrid_core]
}

# ================= SPOKE 3 INSTANCE (Ireland) =================
resource "aws_instance" "spoke3" {
  provider                    = aws.ireland
  ami                         = data.aws_ami.ubuntu_ireland.id
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.spoke3.id
  private_ip                  = var.spoke3_instance_ip
  vpc_security_group_ids      = [aws_security_group.spoke3_ec2.id]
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
    activation_code = aws_ssm_activation.spoke3.activation_code
    activation_id   = aws_ssm_activation.spoke3.id
    region          = var.region
  })
  user_data_replace_on_change = true

  tags = {
    Name = "${var.project}-private-instance03"
  }

  depends_on = [
    aws_route_table_association.spoke3,
    aws_route_table.hub,
    aws_route53_zone_association.spoke3,
    aws_vpc_security_group_ingress_rule.vpce_from_spoke3,
    aws_vpc_security_group_egress_rule.spoke3_to_hub,
    aws_route53_record.endpoint,
    aws_route_table_association.hub,
    aws_route_table_association.hub_secondary,
  ]
}

# ================= PHASE 4 OUTPUTS =================
output "spoke3_vpc_id" {
  value = aws_vpc.spoke3.id
}

output "spoke3_peering_id" {
  value = aws_vpc_peering_connection.hub_spoke3.id
}

output "spoke3_instance_id" {
  value = aws_instance.spoke3.id
}

