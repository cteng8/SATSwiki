# AWS setup for ECR and EC2

The AWS side of [`README.md`](./README.md)'s `ecr` mode. Three things are set up once, by someone
with administrator rights in the AWS account:

1. **An ECR repository** the image is pushed to.
2. **A push identity** for each person who builds: rights to push to that one repository.
3. **An instance role** for the EC2 instance: rights to pull from that one repository.

Nobody ends up with more than they need. Builders can push to `wiki` and nothing else, the server
can only pull, and no long-lived access keys sit on the server.

Throughout, replace:

| Placeholder | Meaning | Example |
| ----------- | ------- | ------- |
| `<account>` | The 12-digit AWS account ID | `123456789012` |
| `<region>` | The region of the EC2 instance; ECR and EC2 must be in the same one | `us-east-1` |
| `<instance-id>` | The EC2 instance | `i-0abc123def4567890` |

The commands use the AWS CLI, run by an administrator. Each step also says where it lives in the
AWS console. JSON policy files are written to the current directory, then passed with `file://`.

## 1. The ECR repository

```sh
aws ecr create-repository \
  --repository-name wiki \
  --region <region> \
  --image-scanning-configuration scanOnPush=true \
  --image-tag-mutability MUTABLE
```

- **Scan on push** checks each image for known vulnerabilities. Results are under
  **ECR → Repositories → wiki → Images**.
- **Tags are mutable** because `build.sh` moves `latest` to every new push. The timestamped tag of
  each build is never reused, so deploy by that one.

Without a cleanup rule, every build is kept, and storage is billed per GB. This lifecycle policy keeps
the 30 most recent images and drops anything that lost all its tags:

```sh
cat > ecr-lifecycle.json <<'EOF'
{
  "rules": [
    {
      "rulePriority": 1,
      "description": "Drop untagged images after a day",
      "selection": { "tagStatus": "untagged", "countType": "sinceImagePushed", "countUnit": "days", "countNumber": 1 },
      "action": { "type": "expire" }
    },
    {
      "rulePriority": 2,
      "description": "Keep the 30 most recent images",
      "selection": { "tagStatus": "any", "countType": "imageCountMoreThan", "countNumber": 30 },
      "action": { "type": "expire" }
    }
  ]
}
EOF
aws ecr put-lifecycle-policy --repository-name wiki --region <region> \
  --lifecycle-policy-text file://ecr-lifecycle.json
```

Console: **ECR → Private registry → Repositories → Create repository**, then the repository's
**Lifecycle policy** tab.

## 2. Push rights for builders

The policy every builder needs. `ecr:GetAuthorizationToken` can't be limited to one repository (it
issues the registry login), so it is granted on `*`. Everything else is limited to the `wiki`
repository:

```sh
cat > wiki-ecr-push.json <<'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "RegistryLogin",
      "Effect": "Allow",
      "Action": "ecr:GetAuthorizationToken",
      "Resource": "*"
    },
    {
      "Sid": "PushToWikiRepository",
      "Effect": "Allow",
      "Action": [
        "ecr:BatchCheckLayerAvailability",
        "ecr:InitiateLayerUpload",
        "ecr:UploadLayerPart",
        "ecr:CompleteLayerUpload",
        "ecr:PutImage",
        "ecr:BatchGetImage",
        "ecr:GetDownloadUrlForLayer",
        "ecr:DescribeImages",
        "ecr:DescribeRepositories"
      ],
      "Resource": "arn:aws:ecr:<region>:<account>:repository/wiki"
    }
  ]
}
EOF
```

How a builder gets it depends on how people sign in to AWS. Use **one** of the two options below.

### Option A: IAM Identity Center (recommended)

Builders sign in with their organisation account and get short-lived credentials. Nothing secret is
stored on their machine for long.

1. **IAM Identity Center → Permission sets → Create permission set → Custom permission set.** Name it
   `WikiImagePush` and paste `wiki-ecr-push.json` as the inline policy. A session duration of 8 hours
   covers a working day.
2. **IAM Identity Center → AWS accounts →** select the account **→ Assign users or groups.** Pick the
   builders, or a group such as `wiki-builders`, then the `WikiImagePush` permission set.
3. **Each builder, in WSL:**
   ```sh
   aws configure sso            # start URL and region from IAM Identity Center's dashboard;
                                # choose the account and WikiImagePush; name the profile e.g. wiki
   export AWS_PROFILE=wiki      # add to ~/.bashrc to keep it
   aws sso login                # again whenever the session expires
   ```

### Option B: an IAM user with access keys

Use this only where Identity Center isn't available. The keys don't expire on their own, so rotate
them and never commit them.

```sh
aws iam create-policy --policy-name WikiImagePush --policy-document file://wiki-ecr-push.json
aws iam create-group --group-name wiki-builders
aws iam attach-group-policy --group-name wiki-builders \
  --policy-arn arn:aws:iam::<account>:policy/WikiImagePush

aws iam create-user --user-name <builder-name>
aws iam add-user-to-group --user-name <builder-name> --group-name wiki-builders
aws iam create-access-key --user-name <builder-name>   # hand the key pair to the builder, once
```

Then the builder runs `aws configure` in WSL and enters the key pair and `<region>`.

Console: **IAM → Policies → Create policy** (JSON tab), **IAM → User groups**, **IAM → Users →
Security credentials → Create access key**.

### Check it, as the builder

```sh
aws sts get-caller-identity                                  # the expected user or SSO role
aws ecr describe-repositories --repository-names wiki --region <region>
```

Then `ECR_REGISTRY=<account>.dkr.ecr.<region>.amazonaws.com bash dev/build/build.sh ecr`.

## 3. Pull rights for the EC2 instance

The instance gets an **IAM role** through an **instance profile**. It receives credentials from the
instance metadata service and rotates them automatically, so no access keys go on the server.

```sh
# Who may use the role: EC2 instances
cat > ec2-trust.json <<'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Service": "ec2.amazonaws.com" },
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF

# What the role may do: pull from the wiki repository, nothing else
cat > wiki-ecr-pull.json <<'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "RegistryLogin",
      "Effect": "Allow",
      "Action": "ecr:GetAuthorizationToken",
      "Resource": "*"
    },
    {
      "Sid": "PullFromWikiRepository",
      "Effect": "Allow",
      "Action": [
        "ecr:BatchCheckLayerAvailability",
        "ecr:BatchGetImage",
        "ecr:GetDownloadUrlForLayer"
      ],
      "Resource": "arn:aws:ecr:<region>:<account>:repository/wiki"
    }
  ]
}
EOF

aws iam create-role --role-name wiki-ec2 --assume-role-policy-document file://ec2-trust.json
aws iam put-role-policy --role-name wiki-ec2 --policy-name wiki-ecr-pull \
  --policy-document file://wiki-ecr-pull.json

# Optional, recommended: shell access through Systems Manager Session Manager instead of SSH,
# so port 22 can stay closed
aws iam attach-role-policy --role-name wiki-ec2 \
  --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore

# An instance takes a role through an instance profile
aws iam create-instance-profile --instance-profile-name wiki-ec2
aws iam add-role-to-instance-profile --instance-profile-name wiki-ec2 --role-name wiki-ec2

# Attach it to the instance (no restart needed)
aws ec2 associate-iam-instance-profile --instance-id <instance-id> \
  --iam-instance-profile Name=wiki-ec2 --region <region>
```

Console: **IAM → Roles → Create role → AWS service → EC2**, then add the inline policy. The console
creates the instance profile for you. Then **EC2 → Instances →** select **→ Actions → Security →
Modify IAM role**.

### Check it, on the instance

```sh
aws sts get-caller-identity     # Arn should end in assumed-role/wiki-ec2/<instance-id>
docker pull <account>.dkr.ecr.<region>.amazonaws.com/wiki:latest
```

`docker pull` works without `docker login` once `amazon-ecr-credential-helper` is installed and
`~/.docker/config.json` is `{ "credsStore": "ecr-login" }` (see [`README.md`](./README.md)).

## Networking the roles depend on

IAM decides what is *allowed*. The instance still has to *reach* the services.

- **ECR from the instance:** outbound HTTPS (443). In a public subnet that's the default. In a
  private subnet, use either a NAT gateway or VPC endpoints for `com.amazonaws.<region>.ecr.api`,
  `com.amazonaws.<region>.ecr.dkr` and an S3 gateway endpoint (image layers are served from S3).
- **RDS from the instance:** the database's security group allows inbound 5432 **from the
  instance's security group**, not from an IP range. RDS needs no IAM permission for this: the wiki
  signs in with the database user and password in its `DB_*` settings.
- **Session Manager** (if attached above): the instance reaches `ssm`, `ssmmessages` and
  `ec2messages` over 443, the same way as ECR.

## If the builders and the server are in different AWS accounts

The push policy goes in the builders' account, the repository and role in the server's, and the
repository additionally has to name the builders' account. In the account owning the repository:

```sh
cat > ecr-repo-policy.json <<'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "BuildersPush",
      "Effect": "Allow",
      "Principal": { "AWS": "arn:aws:iam::<builders-account>:root" },
      "Action": [
        "ecr:BatchCheckLayerAvailability",
        "ecr:InitiateLayerUpload",
        "ecr:UploadLayerPart",
        "ecr:CompleteLayerUpload",
        "ecr:PutImage",
        "ecr:BatchGetImage",
        "ecr:GetDownloadUrlForLayer"
      ]
    }
  ]
}
EOF
aws ecr set-repository-policy --repository-name wiki --region <region> \
  --policy-text file://ecr-repo-policy.json
```

`:root` means "whoever that account's own IAM policies allow". The builders still need
`WikiImagePush` in their own account, with its `Resource` pointing at the repository's ARN in the
other account. Within a single account, none of this is needed.

## What the setup gives you

| Identity | Can | Can't |
| -------- | --- | ----- |
| Builders (`WikiImagePush`) | Log in to the registry; push and read images in `wiki` | Touch any other repository, delete images, change the repository or its policies |
| The instance (`wiki-ec2`) | Log in to the registry; pull images from `wiki`; optionally accept Session Manager sessions | Push, delete, or reach any other repository |

To revoke a builder, remove them from the permission set assignment or the `wiki-builders` group;
for Option B, also delete their access keys. To revoke the server, detach the role under
**EC2 → Actions → Security → Modify IAM role**.
