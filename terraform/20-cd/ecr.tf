resource "aws_ecr_repository" "app" {
  name                 = "${var.project}/${var.ecr_repository_name}"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true # lab: destroy removes the images too

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }

  tags = {
    Name = "${local.name_prefix}-${var.ecr_repository_name}"
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged images after 7 days"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 7
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep the 20 most recent images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = 20
        }
        action = { type = "expire" }
      }
    ]
  })
}

# The kubelet on ROSA workers uses the node instance role through the
# ECR credential provider. Granting read-only ECR is enough to pull.
resource "aws_iam_role_policy_attachment" "worker_ecr_pull" {
  count      = var.attach_ecr_pull_to_worker_role ? 1 : 0
  role       = element(split("/", var.worker_role_arn), length(split("/", var.worker_role_arn)) - 1)
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}
