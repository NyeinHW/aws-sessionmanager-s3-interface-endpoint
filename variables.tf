variable "region" {
  description = "Region for the hub and spoke 1"
  type        = string
  default     = "ap-southeast-1" # Singapore
}

variable "project" {
  description = "Name prefix for every resource"
  type        = string
  default     = "hello-cloud"
}

variable "instance_type" {
  type    = string
  default = "t3.micro"
}

# ---------- Hub ----------
variable "hub_vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

variable "hub_subnet_cidr" {
  type    = string
  default = "10.0.1.0/24"
}

# ---------- Spoke 1 (Singapore) ----------
variable "spoke1_vpc_cidr" {
  type    = string
  default = "10.10.0.0/16"
}

variable "spoke1_subnet_cidr" {
  type    = string
  default = "10.10.1.0/24"
}

variable "spoke1_instance_ip" {
  type    = string
  default = "10.10.1.201"
}

variable "owner" {
  type    = string
  default = "Nyein Hsu Wai"
}
variable "enable_multi_az" {
  description = "Deploy shared endpoint ENIs in two Singapore AZs"
  type        = bool
  default     = true
}
variable "hub_secondary_subnet_cidr" {
  type    = string
  default = "10.0.2.0/24"
}
variable "enable_legacy_ec2messages" {
  description = "Keep the original legacy messaging endpoint for compatibility"
  type        = bool
  default     = true
}
variable "allow_bucket_force_destroy" {
  type    = bool
  default = false
}
