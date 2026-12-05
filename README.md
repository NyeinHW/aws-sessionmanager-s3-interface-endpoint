# AWS Systems Manager and S3 Centralized Endpoint Lab

This Terraform project creates a private, multi-region AWS network in which EC2 instances in spoke VPCs connect to AWS services through centralized interface VPC endpoints in a hub VPC.

The lab does not use an internet gateway or NAT gateway. Private EC2 instances reach Systems Manager and Amazon S3 through VPC peering and DNS-resolved interface endpoint ENIs.

## High-Level Architecture

```mermaid
flowchart LR
    USER[Administrator] -->|Start Session / AWS API| SSM[AWS Systems Manager]
    SSM <-->|SSM control channel| ENDPOINTS

    subgraph SG["Singapore - ap-southeast-1"]
        subgraph HUB["Hub VPC 10.0.0.0/16"]
            ENDPOINTS["Interface VPC endpoints<br/>SSM, SSM Messages,<br/>EC2 Messages, S3"]
            PHZ["Route 53 private hosted zones"]
            HUBRT["Hub route tables"]
        end

        subgraph SPOKE1["Spoke 1 VPC 10.10.0.0/16"]
            EC2_1["Private EC2 instance<br/>IAM instance profile"]
        end
    end

    subgraph TK["Tokyo - ap-northeast-1"]
        subgraph SPOKE2["Spoke 2 VPC 172.16.0.0/16"]
            EC2_2["Private EC2 instance<br/>SSM Hybrid Activation"]
        end
    end

    subgraph IE["Ireland - eu-west-1"]
        subgraph SPOKE3["Spoke 3 VPC 192.168.0.0/16"]
            EC2_3["Private EC2 instance<br/>SSM Hybrid Activation"]
        end
    end

    EC2_1 <-->|Inter-VPC peering| HUB
    EC2_2 <-->|Inter-region peering| HUB
    EC2_3 <-->|Inter-region peering| HUB

    EC2_1 & EC2_2 & EC2_3 -->|HTTPS :443| PHZ
    PHZ -->|Alias to endpoint ENI| ENDPOINTS
    ENDPOINTS -->|AWS PrivateLink| SSM
    ENDPOINTS --> S3["Amazon S3 test bucket"]
```

## Regions and VPCs

| Location | VPC role | VPC CIDR | Subnet CIDR | Instance IP |
|---|---|---:|---:|---:|
| Singapore (`ap-southeast-1`) | Hub | `10.0.0.0/16` | `10.0.1.0/24` (and optional `10.0.2.0/24`) | - |
| Singapore (`ap-southeast-1`) | Spoke 1 | `10.10.0.0/16` | `10.10.1.0/24` | `10.10.1.201` |
| Tokyo (`ap-northeast-1`) | Spoke 2 | `172.16.0.0/16` | `172.16.1.0/24` | `172.16.1.201` |
| Ireland (`eu-west-1`) | Spoke 3 | `192.168.0.0/16` | `192.168.1.0/24` | `192.168.1.201` |

The CIDRs do not overlap, so the hub and spoke route tables can advertise unambiguous routes over VPC peering.

## How the AWS Services Connect

### Core Lab Purpose

The main goal of this project is to demonstrate how private EC2 workloads reach AWS services **through centralized interface VPC endpoints**, with **Route 53 private hosted zones providing private DNS** and the **SSM Agent maintaining Session Manager connectivity**.

The hub and spoke design separates the AWS service entry point from the workloads:

- **Spoke VPCs** contain private EC2 instances and no internet access.
- **Hub VPC** contains interface endpoint Elastic Network Interfaces (ENIs).
- **VPC peering** carries private HTTPS traffic between each spoke and the hub.
- **Route 53 private hosted zones** make AWS service names resolve to the hub endpoint ENIs.
- **SSM Agent** connects each instance to AWS Systems Manager, allowing an administrator to open a session without SSH or public IP addresses.

### Interface VPC Endpoints

Interface endpoints are AWS PrivateLink endpoints that create endpoint-specific network interfaces in the selected subnets. The endpoint DNS names resolve to private IP addresses belonging to those ENIs instead of public AWS service addresses.

The hub deploys the following interface endpoint types:

| Endpoint | AWS service name | Used for |
|---|---|---|
| SSM | `com.amazonaws.<region>.ssm` | SSM API/control-plane requests |
| SSM Messages | `com.amazonaws.<region>.ssmmessages` | Interactive Session Manager messages |
| EC2 Messages | `com.amazonaws.<region>.ec2messages` | Legacy SSM messaging compatibility |
| S3 | `com.amazonaws.<region>.s3` | Private S3 API access |

The endpoints are placed in the hub's primary and optional secondary subnets. With `enable_multi_az = true`, endpoint ENIs are created across two Availability Zones for endpoint availability.

The spoke instance security groups have egress rules for TCP 443 to the hub endpoint subnet CIDRs. The hub endpoint security group allows TCP 443 only from the configured spoke instance IP addresses:

```text
Private EC2 / SSM Agent
  -> TCP 443 to private service hostname
  -> Route 53 private hosted zone
  -> private hub endpoint ENI IP
  -> AWS service through AWS PrivateLink
```

Interface endpoints do not provide internet access. They provide private connectivity to the specified AWS services. This project does not create NAT or internet gateways.

### Route 53 Private Hosted Zones

AWS interface endpoints do not require public DNS when private hosted zones override the normal regional service hostnames.

The project creates private hosted zones in the hub with names such as:

- `ssm.ap-southeast-1.amazonaws.com`
- `ssmmessages.ap-southeast-1.amazonaws.com`
- `ec2messages.ap-southeast-1.amazonaws.com`
- `s3.ap-southeast-1.amazonaws.com`

Each zone is initially associated with the hub VPC and then associated with the spoke VPCs. A cross-region association is used for Tokyo and Ireland because those VPCs belong to a different AWS region from the hub.

The A records are aliases to the interface endpoint DNS entries, so the private service names resolve to the central endpoint ENIs instead of public endpoints:

```text
ssm.ap-southeast-1.amazonaws.com
  -> alias -> hub SSM interface endpoint

ssmmessages.ap-southeast-1.amazonaws.com
  -> alias -> hub SSM Messages interface endpoint

s3.ap-southeast-1.amazonaws.com
  -> alias -> hub S3 interface endpoint

<bucket>.s3.ap-southeast-1.amazonaws.com
  -> wildcard alias -> hub S3 interface endpoint
```

The hub endpoint resources use `private_dns_enabled = false` because the project explicitly manages service DNS through Route 53. Without the private hosted zone associations, a spoke could resolve the public AWS hostname and route traffic outside the private peering design.

For cross-region spokes, VPC route 53 zone associations include `vpc_region` so Route 53 associates the regional VPC with the Singapore-hosted zone.

### SSM Agent and Managed-Node Types

The SSM Agent is the software component on each EC2 instance that opens and maintains the communication session with AWS Systems Manager. Session Manager traffic uses HTTPS through the centralized SSM endpoints.

There are two registration methods in this project:

#### EC2-managed node: Singapore spoke 1

- The Ubuntu EC2 instance is created with an IAM instance profile.
- The instance profile role has the `AmazonSSMManagedInstanceCore` managed policy.
- No activation code or activation ID is required.
- The EC2 instance identity is its EC2 instance profile credentials.
- The standard SSM Agent is preinstalled on the selected Ubuntu 22.04 AMI.
- The instance appears in Fleet Manager under the normal EC2-managed node resource type.

#### Hybrid-managed nodes: Tokyo and Ireland

- The EC2 instances do not receive IAM instance profiles.
- Each spoke creates a one-use SSM activation and a dedicated hybrid IAM role.
- The role has the `AmazonSSMManagedInstanceCore` managed policy.
- Terraform passes activation credentials to `register.sh.tftpl` as instance user data.
- The script stops and starts the SSM Agent while registering it with SSM in Singapore:

  ```text
  activation code + activation ID + Singapore region
    -> amazon-ssm-agent -register
    -> SSM creates a hybrid-managed node
  ```

- The script retries registration and logs to `/var/log/hybrid-registration.log`.
- Activation credentials are not shell-traced or persisted in normal Terraform output.
- The instances appear in Systems Manager as `ManagedInstance` resource types.

### Systems Manager Session Manager

1. An administrator runs `aws ssm start-session --target <instance-id> --region ap-southeast-1`.
2. AWS Systems Manager creates and manages the encrypted session channel.
3. The SSM Agent on the instance uses private DNS names for `ssm.<region>.amazonaws.com` and `ssmmessages.<region>.amazonaws.com`.
4. Route 53 private hosted zones resolve those names to the interface endpoint ENIs in the Singapore hub VPC.
5. The spoke route tables send traffic toward the hub CIDR over the appropriate VPC peering connection.
6. The hub endpoint security group accepts HTTPS (`TCP 443`) only from the configured spoke instance IP addresses.
7. The agent communicates bidirectionally with Systems Manager through SSM and SSM Messages.
8. Session Manager delivers the interactive session over this channel; SSH and public IP connectivity are not required.

The Singapore instance is a normal EC2-managed node and uses the `AmazonSSMManagedInstanceCore` IAM instance profile. The Tokyo and Ireland instances are registered as hybrid-managed nodes using one-time Systems Manager activation credentials. Their EC2 instances do not receive IAM instance profiles.

The optional `ec2messages` interface endpoint is enabled by `enable_legacy_ec2messages`; it is retained for compatibility with older session flows.

### Amazon S3

The project creates an interface VPC endpoint for S3 in the hub because gateway endpoints cannot route across VPC peering.

1. An instance uses an S3 regional hostname such as `s3.ap-southeast-1.amazonaws.com`.
2. Route 53 private hosted zones associated with the hub and spoke VPCs resolve both the apex and bucket hostnames:
   - `s3.ap-southeast-1.amazonaws.com`
   - `*.s3.ap-southeast-1.amazonaws.com`
3. DNS points to the hub S3 interface endpoint. The VPC peering route sends the instance traffic to the hub endpoint.
4. AWS PrivateLink carries the HTTPS request to S3 without public internet routing.

The test bucket is private, AES-256 encrypted, blocks public access, and denies requests that do not use TLS.

### Cross-Region DNS and Peering

The hub owns the interface endpoints and Route 53 private hosted zones in Singapore. Tokyo and Ireland:

- Have inter-region VPC peering connections to the Singapore hub.
- Associate the hub-owned private hosted zones with their regional VPCs.
- Route hub CIDRs to the peering connections.
- Register SSM Agents using the Singapore SSM regional endpoint.
- Reach the Singapore endpoint ENIs over inter-region peering and HTTPS.

## Resource Layout

| File | Purpose |
|---|---|
| `main.tf` | Hub VPC, Singapore spoke, peering, route tables, endpoint security groups, SSM endpoints, hosted zones, IAM, and EC2 instance |
| `s3.tf` | S3 interface endpoint, S3 private hosted zones, test bucket, bucket policy, and S3 outputs |
| `tokyo.tf` | Tokyo VPC, inter-region peering, hybrid activation, route and security rules, and EC2 instance |
| `ireland.tf` | Ireland VPC, inter-region peering, hybrid activation, route and security rules, and EC2 instance |
| `providers.tf` | Singapore, Tokyo, and Ireland AWS providers |
| `variables.tf` | Region, CIDR, instance, endpoint, and bucket settings |
| `data.tf` | Canonical Ubuntu AMI lookup for Singapore |
| `outputs.tf` | VPC, endpoint, instance, and Session Manager outputs |
| `templates/register.sh.tftpl` | Registers Tokyo and Ireland EC2 instances with SSM as hybrid nodes |

## Prerequisites

- Terraform `>= 1.5.0`
- AWS CLI
- AWS credentials allowed to create VPC, EC2, IAM, SSM, S3, and Route 53 resources
- AWS account resources in Singapore, Tokyo, and Ireland

## Deploy

Authenticate Terraform and the AWS CLI to the target account, then run:

```bash
terraform init
terraform fmt
terraform validate
terraform plan -out lab.tfplan
terraform apply lab.tfplan
```

The project file [terraform.tfvars](terraform.tfvars) overrides the default project name and enables both multi-AZ endpoints and the legacy EC2 Messages endpoint.

## Key Settings

| Variable | Default | Effect |
|---|---:|---|
| `region` | `ap-southeast-1` | Hub and Singapore spoke region |
| `project` | `hello-cloud` | Default resource name prefix; the tfvars file uses `nyein` |
| `enable_multi_az` | `true` | Adds an endpoint subnet and ENIs in a second Singapore AZ |
| `enable_legacy_ec2messages` | `true` | Adds the legacy `ec2messages` interface endpoint |
| `allow_bucket_force_destroy` | `false` | Permits Terraform to destroy a non-empty test bucket |

## Verify

Get the outputs:

```bash
terraform output
```

Start a Session Manager session for the Singapore instance:

```bash
terraform output -raw start_session_spoke1 | sh
```

Or start a session by instance ID:

```bash
aws ssm start-session \
  --target "$(terraform output -raw spoke1_instance_id)" \
  --region ap-southeast-1
```

For Tokyo and Ireland, confirm hybrid node registration:

```bash
aws ssm describe-instance-information \
  --region ap-southeast-1 \
  --filters Key=ResourceType,Values=ManagedInstance
```

Test S3 DNS and private access from a managed instance:

```bash
getent hosts s3.ap-southeast-1.amazonaws.com
aws s3 ls
aws s3 cp \
  s3://"$(terraform output -raw hellocloud_bucket)"/hellocloud.txt -
```

To inspect endpoint connectivity, use Session Manager and run:

```bash
curl -I https://s3.ap-southeast-1.amazonaws.com
sudo snap logs amazon-ssm-agent
```

## Cleanup

```bash
terraform destroy
```

Set `allow_bucket_force_destroy = true` first if the test bucket contains objects that Terraform must remove.
