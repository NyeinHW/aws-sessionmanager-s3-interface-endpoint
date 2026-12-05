output "hub_vpc_id" {
  value = aws_vpc.hub.id
}

output "spoke1_vpc_id" {
  value = aws_vpc.spoke1.id
}

output "peering_id" {
  value = aws_vpc_peering_connection.hub_spoke1.id
}

output "hub_endpoint_ids" {
  value = { for k, v in aws_vpc_endpoint.hub : k => v.id }
}

output "hub_endpoint_dns" {
  value = { for k, v in aws_vpc_endpoint.hub : k => v.dns_entry[0].dns_name }
}

output "private_hosted_zone_ids" {
  value = { for k, v in aws_route53_zone.endpoint : k => v.zone_id }
}

output "spoke1_instance_id" {
  value = aws_instance.spoke1.id
}

output "spoke1_instance_ip" {
  value = aws_instance.spoke1.private_ip
}

output "start_session_spoke1" {
  value = "aws ssm start-session --target ${aws_instance.spoke1.id} --region ${var.region}"
}

output "spoke_instance_ips" {
  value = {
    singapore = aws_instance.spoke1.private_ip
    tokyo     = aws_instance.spoke2.private_ip
    ireland   = aws_instance.spoke3.private_ip
  }
}
output "hub_endpoint_subnets" {
  value = local.hub_endpoint_subnet_ids
}
