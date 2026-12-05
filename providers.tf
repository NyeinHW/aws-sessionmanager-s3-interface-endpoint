provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = var.project
      Owner     = var.owner
      ManagedBy = "Terraform"
    }
  }
}


# ---------- Tokyo (Phase 3 - spoke 2) ----------
provider "aws" {
  alias  = "tokyo"
  region = var.spoke2_region

  default_tags {
    tags = {
      Project   = var.project
      Owner     = var.owner
      ManagedBy = "Terraform"
    }
  }
}

provider "aws" {
  alias  = "ireland"
  region = var.spoke3_region
  default_tags {
    tags = {
      Project   = var.project
      Owner     = var.owner
      ManagedBy = "Terraform"
    }
  }
}
