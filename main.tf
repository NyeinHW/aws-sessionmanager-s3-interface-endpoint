# ================= HUB VPC =================
resource "aws_vpc" "hub" {
  cidr_block           = var.hub_vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${var.project}-hub-vpc"
  }
}

resource "aws_subnet" "hub" {
  vpc_id            = aws_vpc.hub.id
  cidr_block        = var.hub_subnet_cidr
  availability_zone = "${var.region}a"

  tags = {
    Name = "${var.project}-hub-subnet"
  }
}

# Optional second AZ for all shared endpoints.
resource "aws_subnet" "hub_secondary" {
  count             = var.enable_multi_az ? 1 : 0
  vpc_id            = aws_vpc.hub.id
  cidr_block        = var.hub_secondary_subnet_cidr
  availability_zone = "${var.region}b"
  tags              = { Name = "${var.project}-hub-subnet-b" }
}

locals {
  hub_endpoint_subnet_ids = concat([aws_subnet.hub.id], aws_subnet.hub_secondary[*].id)
  hub_endpoint_cidrs      = concat([var.hub_subnet_cidr], var.enable_multi_az ? [var.hub_secondary_subnet_cidr] : [])
}

resource "aws_route_table_association" "hub_secondary" {
  count          = var.enable_multi_az ? 1 : 0
  subnet_id      = aws_subnet.hub_secondary[0].id
  route_table_id = aws_route_table.hub.id
}

# ================= SPOKE 1 VPC =================
resource "aws_vpc" "spoke1" {
  cidr_block           = var.spoke1_vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${var.project}-spoke1-vpc"
  }
}

resource "aws_subnet" "spoke1" {
  vpc_id                  = aws_vpc.spoke1.id
  cidr_block              = var.spoke1_subnet_cidr
  availability_zone       = "${var.region}a"
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.project}-spoke1-subnet"
  }
}

# ================= VPC PEERING (Hub <-> Spoke1) =================
resource "aws_vpc_peering_connection" "hub_spoke1" {
  vpc_id      = aws_vpc.hub.id
  peer_vpc_id = aws_vpc.spoke1.id
  auto_accept = true

  tags = {
    Name = "${var.project}-hub-spoke1-peering"
  }
}

# ================= ROUTE TABLES =================
resource "aws_route_table" "hub" {
  vpc_id = aws_vpc.hub.id

  route {
    cidr_block                = var.spoke1_vpc_cidr
    vpc_peering_connection_id = aws_vpc_peering_connection.hub_spoke1.id
  }

  # ---------- Phase 3: Tokyo ----------
  route {
    cidr_block                = var.spoke2_vpc_cidr
    vpc_peering_connection_id = aws_vpc_peering_connection_accepter.spoke2.id
  }

  route {
    cidr_block                = var.spoke3_vpc_cidr
    vpc_peering_connection_id = aws_vpc_peering_connection_accepter.spoke3.id
  }

  tags = {
    Name = "${var.project}-hub-rt"
  }
}

resource "aws_route_table_association" "hub" {
  subnet_id      = aws_subnet.hub.id
  route_table_id = aws_route_table.hub.id
}

resource "aws_route_table" "spoke1" {
  vpc_id = aws_vpc.spoke1.id

  route {
    cidr_block                = var.hub_vpc_cidr
    vpc_peering_connection_id = aws_vpc_peering_connection.hub_spoke1.id
  }

  tags = {
    Name = "${var.project}-spoke1-rt"
  }
}

resource "aws_route_table_association" "spoke1" {
  subnet_id      = aws_subnet.spoke1.id
  route_table_id = aws_route_table.spoke1.id
}

# ================= SG: Hub VPC endpoints =================
resource "aws_security_group" "vpce" {
  name        = "${var.project}-hub-vpce-sg"
  description = "Allow HTTPS from spoke VPCs to the centralized endpoints"
  vpc_id      = aws_vpc.hub.id

  tags = {
    Name = "${var.project}-hub-vpce-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "vpce_from_spoke1" {
  security_group_id = aws_security_group.vpce.id
  cidr_ipv4         = "${var.spoke1_instance_ip}/32"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "HTTPS from spoke1"
}

# ================= SG: Spoke1 instance =================
resource "aws_security_group" "spoke1_ec2" {
  name        = "${var.project}-spoke1-ec2-sg"
  description = "No inbound. Outbound HTTPS to the hub VPC only."
  vpc_id      = aws_vpc.spoke1.id

  tags = {
    Name = "${var.project}-spoke1-ec2-sg"
  }
}

resource "aws_vpc_security_group_egress_rule" "spoke1_to_hub" {
  security_group_id = aws_security_group.spoke1_ec2.id
  for_each          = toset(local.hub_endpoint_cidrs)
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "HTTPS to the hub VPC endpoints"
}

# ================= HUB INTERFACE VPC ENDPOINTS =================
locals {
  ssm_services = toset(concat(["ssm", "ssmmessages"], var.enable_legacy_ec2messages ? ["ec2messages"] : []))
}

resource "aws_vpc_endpoint" "hub" {
  for_each = local.ssm_services

  vpc_id              = aws_vpc.hub.id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = local.hub_endpoint_subnet_ids
  security_group_ids  = [aws_security_group.vpce.id]
  private_dns_enabled = false # DNS is handled by our own Route 53 private hosted zones

  tags = {
    Name = "${var.project}-hub-vpce-${each.key}"
  }
}

# ================= ROUTE 53 PRIVATE HOSTED ZONES =================
# One zone per service name, e.g. "ssm.ap-southeast-1.amazonaws.com"
resource "aws_route53_zone" "endpoint" {
  for_each = local.ssm_services

  name    = "${each.key}.${var.region}.amazonaws.com"
  comment = "Centralized interface VPC endpoint for ${each.key}"

  # A private hosted zone must be created with at least one VPC
  vpc {
    vpc_id = aws_vpc.hub.id
  }

  # Spoke VPCs are attached with aws_route53_zone_association below
  lifecycle {
    ignore_changes = [vpc]
  }

  tags = {
    Name = "${var.project}-phz-${each.key}"
  }
}

# Associate every zone with spoke1 so the spoke can resolve the names
resource "aws_route53_zone_association" "spoke1" {
  for_each = local.ssm_services

  zone_id = aws_route53_zone.endpoint[each.key].zone_id
  vpc_id  = aws_vpc.spoke1.id
}

# A (alias) record: service name -> hub interface VPC endpoint
resource "aws_route53_record" "endpoint" {
  for_each = local.ssm_services

  zone_id = aws_route53_zone.endpoint[each.key].zone_id
  name    = "${each.key}.${var.region}.amazonaws.com"
  type    = "A"

  alias {
    name                   = aws_vpc_endpoint.hub[each.key].dns_entry[0].dns_name
    zone_id                = aws_vpc_endpoint.hub[each.key].dns_entry[0].hosted_zone_id
    evaluate_target_health = false
  }
}

# ================= IAM =================
resource "aws_iam_role" "ssm" {
  name = "${var.project}-ssm-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
        Action = "sts:AssumeRole"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.ssm.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ssm" {
  name = "${var.project}-ssm-instance-profile"
  role = aws_iam_role.ssm.name
}

# ================= SPOKE 1 EC2 INSTANCE =================
resource "aws_instance" "spoke1" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.spoke1.id
  private_ip                  = var.spoke1_instance_ip
  vpc_security_group_ids      = [aws_security_group.spoke1_ec2.id]
  iam_instance_profile        = aws_iam_instance_profile.ssm.name
  associate_public_ip_address = false

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }

  tags = {
    Name = "${var.project}-private-instance01"
  }

  depends_on = [
    aws_route_table_association.spoke1,
    aws_route53_zone_association.spoke1,
    aws_route53_record.endpoint,
    aws_route_table_association.hub,
    aws_route_table_association.hub_secondary,
    aws_vpc_security_group_ingress_rule.vpce_from_spoke1,
    aws_vpc_security_group_egress_rule.spoke1_to_hub,
    aws_iam_role_policy_attachment.ssm_core,
  ]
}
