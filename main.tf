# --- Terraform Configuration ---
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "ap-south-1"
}

# --- 1. VPC Module (Networking) ---
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "5.1.2"
  name    = "final-3tier-vpc"
  cidr    = "10.0.0.0/16"

  azs              = ["ap-south-1a", "ap-south-1b"]
  public_subnets   = ["10.0.10.0/24", "10.0.11.0/24"] # Web Tier
  private_subnets  = ["10.0.1.0/24", "10.0.2.0/24"]   # App Tier
  database_subnets = ["10.0.20.0/24", "10.0.21.0/24"] # DB Tier

  enable_nat_gateway = true
  single_nat_gateway = true
}

# --- 2. Security Groups ---
resource "aws_security_group" "web_sg" {
  name   = "web-sg"
  vpc_id = module.vpc.vpc_id
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress { 
    from_port = 80
     to_port = 80
      protocol = "tcp"
       cidr_blocks = ["0.0.0.0/0"] 
    }

  egress {
     from_port = 0
      to_port = 0
       protocol = "-1"
       cidr_blocks = ["0.0.0.0/0"]
        }
}

resource "aws_security_group" "app_sg" {
  name   = "app-sg"
  vpc_id = module.vpc.vpc_id
  ingress { 
    from_port = 80
     to_port = 80
     protocol = "tcp"
     
     cidr_blocks = ["10.0.0.0/16"] 
     }
  egress { 
    from_port = 0
     to_port = 0
      protocol = "-1"
       cidr_blocks = ["0.0.0.0/0"]
        }
}

resource "aws_security_group" "db_sg" {
  name   = "db-sg"
  vpc_id = module.vpc.vpc_id
  ingress { 
    from_port = 3306
   to_port = 3306
    protocol = "tcp"
     security_groups = [aws_security_group.app_sg.id] 
     }
}

# --- 3. External Load Balancer (Web ALB) ---
resource "aws_lb" "web_alb" {
  name               = "web-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.web_sg.id]
  subnets            = module.vpc.public_subnets
  depends_on = [module.vpc.aws_internet_gateway]
}

resource "aws_lb_target_group" "web_tg" {
  name     = "web-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = module.vpc.vpc_id

  health_check {
    path                = "/"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
    matcher             = "200-399" 
  }
}


resource "aws_lb_listener" "web_listener" {
  load_balancer_arn = aws_lb.web_alb.arn
  port              = 80
  protocol          = "HTTP"
  default_action { 
    type = "forward"
    target_group_arn = aws_lb_target_group.web_tg.arn 
    }
}

# --- 4. EC2 Key Pair ---
resource "aws_key_pair" "key" {
  key_name   = "3-tier-key"
  public_key = file("3-tier-key.pub")
}

# --- 5. Web Tier (Auto Scaling with UserData) ---
resource "aws_launch_template" "web_lt" {
  name_prefix   = "web-lt-"
  image_id      = "ami-0ff91eb5c6fe7cc86" # Ubuntu 22.04
  instance_type = "t3.micro"
  key_name      = aws_key_pair.key.key_name
  network_interfaces {
     associate_public_ip_address = true
   security_groups = [aws_security_group.web_sg.id] 
   }

  user_data = base64encode(<<-EOF
  #!/bin/bash
sudo apt update -y
sudo apt install apache2 php libapache2-mod-php php-mysql -y
sudo systemctl start apache2
sudo systemctl enable apache2


sudo rm /var/www/html/index.html

cat <<EOF > /var/www/html/index.php
<!DOCTYPE html>
<html>
<head>
    <title>Gauri Cloud Solutions - Login</title>
    <style>
        body { font-family: Arial, sans-serif; background-color: #f4f4f4; text-align: center; padding-top: 100px; }
        .login-box { background: white; padding: 20px; border-radius: 10px; box-shadow: 0px 0px 10px 0px #000; display: inline-block; }
        input { margin: 10px; padding: 10px; width: 200px; }
        button { background-color: #28a745; color: white; border: none; padding: 10px 20px; cursor: pointer; border-radius: 5px; }
    </style>
</head>
<body>
    <div class="login-box">
        <h2>AWS 3-Tier Support Portal</h2>
        <form>
            <input type="text" placeholder="Username" required><br>
            <input type="password" placeholder="Password" required><br>
            <button type="submit">Login</button>
        </form>
        <p style="color: gray; font-size: 12px;">Infrastructure Verified by Gauri</p>
    </div>
</body>
</html>
EOF
    
  )
}

resource "aws_autoscaling_group" "web_asg" {
  vpc_zone_identifier = module.vpc.public_subnets
  target_group_arns   = [aws_lb_target_group.web_tg.arn]
  desired_capacity    = 1
  max_size            = 2
 min_size            = 1
  launch_template { 
    id = aws_launch_template.web_lt.id
     version = "$Latest" 
     }
}

# --- 6. App Tier (Auto Scaling with UserData) ---
resource "aws_launch_template" "app_lt" {
  name_prefix   = "app-lt-"
  image_id      = "ami-0ff91eb5c6fe7cc86"
  instance_type = "t3.micro"
  key_name      = aws_key_pair.key.key_name
  network_interfaces { security_groups = [aws_security_group.app_sg.id] }

  user_data = base64encode(<<-EOF
    #!/bin/bash
    apt update -y
    apt install python3 python3-pip -y
    echo "App Layer Running" > /home/ubuntu/app_status.txt
  EOF
  )
}

resource "aws_autoscaling_group" "app_asg" {
  vpc_zone_identifier = module.vpc.private_subnets
  desired_capacity    = 1
  max_size            = 2
  min_size            = 1
  launch_template { 
    id = aws_launch_template.app_lt.id
     version = "$Latest" 
     }
}

# --- 7. RDS Instance (Database) ---
resource "aws_db_subnet_group" "db_sng" {
  name       = "db-sng-final"
  subnet_ids = module.vpc.database_subnets
}

resource "aws_db_instance" "db" {
  allocated_storage      = 20
  db_name                = "projectdb"
  engine                 = "mysql"
  instance_class         = "db.t3.micro"
  username               = "admin"
  password               = "Admin12345"
  db_subnet_group_name   = aws_db_subnet_group.db_sng.name
  vpc_security_group_ids = [aws_security_group.db_sg.id]
  skip_final_snapshot    = true
  backup_retention_period = 7
}

# --- 8. S3, SNS & CloudWatch ---
resource "aws_s3_bucket" "backup" { bucket = "final-3tier-bucket-${random_string.s.result}" }
resource "random_string" "s" {
     length = 6
     special = false
      upper = false 
      }

resource "aws_sns_topic" "alerts" { name = "app-alerts" }
resource "aws_sns_topic_subscription" "email" { 
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = "gauridighe43@gmail.com"
}

resource "aws_cloudwatch_metric_alarm" "cpu" {
  alarm_name = "cpu-high"
   comparison_operator = "GreaterThanThreshold"
    evaluation_periods = "2"
  metric_name = "CPUUtilization"
   namespace = "AWS/EC2"
    period = "60"
    statistic = "Average"
     threshold = "70"

  alarm_actions = [aws_sns_topic.alerts.arn]
  dimensions = { AutoScalingGroupName = aws_autoscaling_group.web_asg.name }
}

#---------s3 bucket---------------
resource "aws_s3_bucket" "app_backup" {
  bucket = "gauri-project-backups-2025" 
}

# --- Outputs ---
output "web_url" { value = aws_lb.web_alb.dns_name }
output "db_host" { value = aws_db_instance.db.endpoint }