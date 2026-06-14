variable "aws_region"   {  default = "us-east-1" }
variable "environment"  {  default = "dev" }
variable "project_name" {  default = "devops-p03" }

variable "vpc_cidr" {
  type    = string
  default = "10.1.0.0/16"
}

variable "public_subnet_cidrs" {
  type    = list(string)
  default = ["10.1.1.0/24", "10.1.2.0/24"]
}

variable "private_subnet_cidrs" {
  type    = list(string)
  default = ["10.1.10.0/24", "10.1.11.0/24"]
}

variable "kubernetes_version" {
  type    = string
  default = "1.32"
}

variable "node_instance_type" {
  type    = string
  default = "t3.medium"
}

variable "node_min_size"     { default = 1 }
variable "node_max_size"     { default = 3 }
variable "node_desired_size" { default = 2 }