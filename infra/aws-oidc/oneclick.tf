# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# EDN-H10-0a (ops#50): `alethia-oneclick-ci`, the GitHub-OIDC role the public repo's one-click
# workflow (`.github/workflows/oneclick-aws.yml`, alethialabs#9040) assumes to create, check and
# delete ONE CloudFormation stack from `deploy/oneclick/aws-cloudformation.yaml`.
#
# ALSO the applied self-host stack proof (alethialabs#8996, `.github/workflows/selfhost-stack-proof.yml`):
# it applies `infra/selfhost/aws` with `extra_tags = {alethia-ci = oneclick}` and
# `iam_path = /alethia-oneclick/`, so its creates fall under the same tag and IAM path as the
# template's. The one thing the template never created is a standalone network interface; the
# Ec2CreateNetworkInterface* statements and the ENI arm of Ec2ManageTagged are for it. Both
# workflows share the oneclick-aws concurrency group, so neither sweeps the other.
#
# WHERE IT LIVES. Not in this stack's default account (the platform account, 270587882865): in the
# e2e nightly account, 556074788436 (founder ruling Q3, 2026-12-08). Everything in this file goes
# through the `aws.oneclick` provider below, which assumes `alethia-e2e-admin` in that account
# (created by the app repo's infra/aws-e2e/bootstrap; assumable from the maintainer's `alethia-sso`
# session since P7) and refuses to run in any other account. The state stays in this stack's
# platform-account bucket, like every other resource here.
#
# WHY CLOUDFORMATION NEEDS MORE THAN THE WORKFLOW CALLS. The workflow passes no `--role-arn`, so
# CloudFormation creates the stack's resources WITH THIS ROLE'S CREDENTIALS. The grants below are
# therefore the workflow's own calls (alethialabs#9040's PR body) PLUS what CloudFormation calls on
# its behalf for the template's resources: a security group, an Elastic IP and its association, a
# launch template, an instance role and instance profile under /alethia-oneclick/, and one t3.large
# instance from Canonical's Ubuntu AMI. The template's Route53 record is conditional on a domain,
# which the CI never passes, so there is no Route53 grant.
#
# HOW IT IS NARROWED.
#   - CloudFormation: only stacks named `alethia-oneclick-ci-*`, created only with the stack tag
#     alethia-ci=oneclick (CloudFormation copies stack tags onto the resources it creates).
#   - EC2: every create must carry alethia-ci=oneclick (aws:RequestTag); every change and delete is
#     on a resource that already carries it (aws:ResourceTag). The ONE exception is the launch
#     template, which CloudFormation creates untagged: it may be created, deleted and launched from
#     only when CloudFormation makes the call (aws:CalledVia), in the one-click region
#     (Ec2LaunchTemplateViaCloudFormation, alethialabs#9289). Tags can be written only as part of
#     one of those creates, or onto a resource that is already tagged, so an untagged resource cannot
#     be pulled into reach by tagging it. Instances: t3.large only, Canonical's AMIs only.
#   - IAM: create/delete/pass only on the path /alethia-oneclick/, the one managed policy the
#     template attaches (AmazonSSMManagedInstanceCore) is the only one that may be attached, and the
#     instance role may be passed to EC2 only. This role itself is on a DIFFERENT path
#     (/alethia-ci/), so it cannot delete or edit itself, and the workflow's verify-empty
#     (`iam list-roles --path-prefix /alethia-oneclick/`) never sees it.
#   - SSM: Run Command with the AWS-RunShellScript document only, on instances tagged
#     alethia-ci=oneclick only.
#   - Region: eu-central-1 only (`oneclick_region`), by resource ARN and by aws:RequestedRegion on the
#     resource-less calls. IAM is global and is held by path instead.
#
# KNOWN LIMIT, stated so nobody reads more into it: IAM has no condition key for the contents of a
# role's TRUST policy, so a role this one creates under /alethia-oneclick/ could trust something
# other than EC2. What such a role can then do is capped by the only attachable policy,
# AmazonSSMManagedInstanceCore (Systems Manager agent calls, including reading this account's SSM
# parameters). No inline policy (`iam:PutRolePolicy`) is granted.

variable "oneclick_account_id" {
  description = "The AWS account the one-click CI role lives in: the e2e nightly account (founder ruling Q3, 2026-12-08)."
  type        = string
  default     = "556074788436"
  validation {
    condition     = can(regex("^[0-9]{12}$", var.oneclick_account_id)) && var.oneclick_account_id != "270587882865"
    error_message = "oneclick_account_id must be a 12-digit account id and never the platform account 270587882865."
  }
}

variable "oneclick_admin_role_name" {
  description = "The role in oneclick_account_id that this stack applies through (infra/aws-e2e/bootstrap in the app repo)."
  type        = string
  default     = "alethia-e2e-admin"
}

variable "oneclick_region" {
  description = "The region oneclick-aws.yml deploys the stack in (its AWS_REGION)."
  type        = string
  default     = "eu-central-1"
}

variable "oneclick_github_environment" {
  description = "The GitHub environment of github_repo whose OIDC subject alone may assume the role (infra/github/environments.tf in the app repo; v* tags and main only)."
  type        = string
  default     = "oneclick"
}

provider "aws" {
  alias               = "oneclick"
  region              = var.oneclick_region
  allowed_account_ids = [var.oneclick_account_id]

  assume_role {
    role_arn     = "arn:aws:iam::${var.oneclick_account_id}:role/${var.oneclick_admin_role_name}"
    session_name = "ops-aws-oidc-oneclick"
  }

  default_tags {
    tags = local.tags
  }
}

locals {
  oneclick_sub        = "repo:${var.github_repo}:environment:${var.oneclick_github_environment}"
  oneclick_tag_key    = "alethia-ci"
  oneclick_tag_value  = "oneclick"
  oneclick_stack_glob = "alethia-oneclick-ci-*"
  oneclick_iam_path   = "/alethia-oneclick/"
  oneclick_role_path  = "/alethia-ci/"
  oneclick_ssm_policy = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  # Canonical's AWS account, the owner of the Ubuntu AMIs the template resolves from
  # /aws/service/canonical/... .
  oneclick_ami_owner      = "099720109477"
  oneclick_instance_types = ["t3.large"]

  oneclick_ec2_arn = "arn:aws:ec2:${var.oneclick_region}:${var.oneclick_account_id}"
}

# The account's GitHub OIDC provider, created by the app repo's infra/aws-e2e (oidc.tf). Adopted,
# never re-created here.
data "aws_iam_openid_connect_provider" "oneclick_github" {
  provider = aws.oneclick
  url      = "https://token.actions.githubusercontent.com"
}

data "aws_iam_policy_document" "oneclick_trust" {
  statement {
    sid     = "GitHubOidcOneclickEnvironment"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.oneclick_github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [local.oneclick_sub]
    }
  }
}

resource "aws_iam_role" "oneclick_ci" {
  provider = aws.oneclick

  name                 = "alethia-oneclick-ci"
  path                 = local.oneclick_role_path
  description          = "One-click CI (alethialabs oneclick-aws.yml): one CloudFormation stack alethia-oneclick-ci-*, tagged alethia-ci=oneclick."
  assume_role_policy   = data.aws_iam_policy_document.oneclick_trust.json
  max_session_duration = 7200
}

data "aws_iam_policy_document" "oneclick_ci" {
  # ── CloudFormation ──────────────────────────────────────────────────────────
  statement {
    sid       = "StackCreateTagged"
    effect    = "Allow"
    actions   = ["cloudformation:CreateStack", "cloudformation:TagResource"]
    resources = ["arn:aws:cloudformation:${var.oneclick_region}:${var.oneclick_account_id}:stack/${local.oneclick_stack_glob}/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.oneclick_tag_key}"
      values   = [local.oneclick_tag_value]
    }
  }

  statement {
    sid    = "StackReadAndDelete"
    effect = "Allow"
    actions = [
      "cloudformation:DeleteStack",
      "cloudformation:DescribeStacks",
      "cloudformation:DescribeStackEvents",
      "cloudformation:DescribeStackResource",
      "cloudformation:DescribeStackResources",
      "cloudformation:GetTemplate",
    ]
    resources = ["arn:aws:cloudformation:${var.oneclick_region}:${var.oneclick_account_id}:stack/${local.oneclick_stack_glob}/*"]
  }

  statement {
    sid       = "StackList"
    effect    = "Allow"
    actions   = ["cloudformation:ListStacks"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.oneclick_region]
    }
  }

  # CloudFormation resolves the template's AWS::SSM::Parameter::Value<AWS::EC2::Image::Id> parameter
  # with the caller's credentials; the parameter is one of AWS's public ones.
  statement {
    sid       = "PublicAmiParameter"
    effect    = "Allow"
    actions   = ["ssm:GetParameters", "ssm:GetParameter"]
    resources = ["arn:aws:ssm:${var.oneclick_region}::parameter/aws/service/canonical/*"]
  }

  # ── EC2: reads ──────────────────────────────────────────────────────────────
  statement {
    sid       = "Ec2Read"
    effect    = "Allow"
    actions   = ["ec2:Describe*"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.oneclick_region]
    }
  }

  # ── EC2: creates must carry the tag ─────────────────────────────────────────
  statement {
    sid    = "Ec2CreateTagged"
    effect = "Allow"
    actions = [
      "ec2:CreateSecurityGroup",
      "ec2:AllocateAddress",
    ]
    resources = [
      "${local.oneclick_ec2_arn}:security-group/*",
      "${local.oneclick_ec2_arn}:elastic-ip/*",
    ]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.oneclick_tag_key}"
      values   = [local.oneclick_tag_value]
    }
  }

  # The self-host stack proof (alethialabs#8996) creates the instance's network interface itself
  # (infra/selfhost/aws: aws_network_interface), so it can be tagged and its EIP associated before
  # boot. Created only with the tag; it also names the subnet, held by the same request tag.
  statement {
    sid     = "Ec2CreateNetworkInterfaceTagged"
    effect  = "Allow"
    actions = ["ec2:CreateNetworkInterface"]
    resources = [
      "${local.oneclick_ec2_arn}:network-interface/*",
      "${local.oneclick_ec2_arn}:subnet/*",
    ]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.oneclick_tag_key}"
      values   = [local.oneclick_tag_value]
    }
  }

  # …into the stack's own (tagged) security group only.
  statement {
    sid       = "Ec2NetworkInterfaceTaggedGroup"
    effect    = "Allow"
    actions   = ["ec2:CreateNetworkInterface"]
    resources = ["${local.oneclick_ec2_arn}:security-group/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.oneclick_tag_key}"
      values   = [local.oneclick_tag_value]
    }
  }

  # RunInstances on its own: aws:RequestTag is a property of the whole request, so listing the
  # instance with the security group or launch template above would let a tagged launch name ANY
  # security group. The launch's other resources are held by the statements below.
  statement {
    sid       = "Ec2RunTaggedInstance"
    effect    = "Allow"
    actions   = ["ec2:RunInstances"]
    resources = ["${local.oneclick_ec2_arn}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.oneclick_tag_key}"
      values   = [local.oneclick_tag_value]
    }
  }

  # The instance may be launched only at the CI's size.
  statement {
    sid       = "Ec2InstanceTypeCap"
    effect    = "Deny"
    actions   = ["ec2:RunInstances"]
    resources = ["${local.oneclick_ec2_arn}:instance/*"]
    condition {
      test     = "StringNotEquals"
      variable = "ec2:InstanceType"
      values   = local.oneclick_instance_types
    }
  }

  # The other resources RunInstances and CreateSecurityGroup act on: the default VPC and subnet, the
  # network interface and root volume created with the instance, a security-group rule.
  statement {
    sid    = "Ec2CreateSupporting"
    effect = "Allow"
    actions = [
      "ec2:CreateSecurityGroup",
      "ec2:RunInstances",
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:AuthorizeSecurityGroupEgress",
    ]
    resources = [
      "${local.oneclick_ec2_arn}:vpc/*",
      "${local.oneclick_ec2_arn}:subnet/*",
      "${local.oneclick_ec2_arn}:network-interface/*",
      "${local.oneclick_ec2_arn}:volume/*",
      "${local.oneclick_ec2_arn}:security-group-rule/*",
    ]
  }

  # RunInstances into the stack's own (tagged) security group only.
  statement {
    sid       = "Ec2LaunchFromTagged"
    effect    = "Allow"
    actions   = ["ec2:RunInstances"]
    resources = ["${local.oneclick_ec2_arn}:security-group/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.oneclick_tag_key}"
      values   = [local.oneclick_tag_value]
    }
  }

  # Canonical's Ubuntu AMIs (and Amazon's own). Canonical publishes its Ubuntu images with the owner
  # ALIAS `amazon`, and for such an image IAM evaluates `ec2:Owner` as "amazon", not as Canonical's
  # account id: run 50347600549 was denied RunInstances on ami-08c2276ddb0b858b2 (owner 099720109477,
  # alias amazon) with only the account id listed. Both values are accepted; the instance type,
  # tag and launch-template statements still bound what can be launched (alethialabs#9289).
  statement {
    sid       = "Ec2LaunchCanonicalAmi"
    effect    = "Allow"
    actions   = ["ec2:RunInstances"]
    resources = ["arn:aws:ec2:${var.oneclick_region}::image/*"]
    condition {
      test     = "StringEquals"
      variable = "ec2:Owner"
      values   = [local.oneclick_ami_owner, "amazon"]
    }
  }

  # Tags may be written as part of one of the creates above, or onto a resource already tagged.
  statement {
    sid       = "Ec2TagOnCreate"
    effect    = "Allow"
    actions   = ["ec2:CreateTags"]
    resources = ["${local.oneclick_ec2_arn}:*/*"]
    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["CreateSecurityGroup", "AllocateAddress", "CreateLaunchTemplate", "RunInstances", "CreateNetworkInterface"]
    }
  }

  # ── EC2: changes and deletes only on tagged resources ───────────────────────
  statement {
    sid    = "Ec2ManageTagged"
    effect = "Allow"
    actions = [
      "ec2:CreateTags",
      "ec2:DeleteTags",
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:AuthorizeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupEgress",
      "ec2:DeleteSecurityGroup",
      "ec2:AssociateAddress",
      "ec2:DisassociateAddress",
      "ec2:ReleaseAddress",
      "ec2:TerminateInstances",
      "ec2:GetConsoleOutput",
      "ec2:DeleteNetworkInterface",
      "ec2:ModifyNetworkInterfaceAttribute",
    ]
    resources = [
      "${local.oneclick_ec2_arn}:security-group/*",
      "${local.oneclick_ec2_arn}:elastic-ip/*",
      "${local.oneclick_ec2_arn}:instance/*",
      "${local.oneclick_ec2_arn}:network-interface/*",
    ]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.oneclick_tag_key}"
      values   = [local.oneclick_tag_value]
    }
  }

  # ── EC2: the launch template, only through CloudFormation ───────────────────
  # CloudFormation does NOT copy stack tags onto AWS::EC2::LaunchTemplate, so its
  # CreateLaunchTemplate carries no alethia-ci=oneclick request tag and the template it creates
  # carries no resource tag: no tag condition can ever match it (every oneclick-aws run until this
  # statement died at the LaunchTemplate resource on AccessDenied, alethialabs#9289). Putting the
  # CI tag into the customer-facing template is not the fix. Instead the launch template is held
  # the way AWS recommends for a CloudFormation-made resource
  # (https://repost.aws/knowledge-center/cloudformation-ec2-iam-runinstances): only when
  # CloudFormation makes the call on this role's behalf (aws:CalledVia; the workflow's own direct
  # calls never carry it), and only in the one-click region. CloudFormation in turn is reachable
  # only for the alethia-oneclick-ci-* stacks above. The self-host stack proof
  # (infra/selfhost/aws) uses no launch template, so it needs none of this.
  #
  # Not granted: ec2:CreateLaunchTemplateVersion and ec2:ModifyLaunchTemplate, which
  # CloudFormation calls only on a stack UPDATE; this role cannot update a stack.
  statement {
    sid    = "Ec2LaunchTemplateViaCloudFormation"
    effect = "Allow"
    actions = [
      "ec2:CreateLaunchTemplate",
      "ec2:DeleteLaunchTemplate",
    ]
    resources = ["${local.oneclick_ec2_arn}:launch-template/*"]
    condition {
      test     = "ForAnyValue:StringEquals"
      variable = "aws:CalledVia"
      values   = ["cloudformation.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.oneclick_region]
    }
  }

  # …and the instance may be launched from such a template, again only by CloudFormation. The
  # instance itself still needs the tag, t3.large and a Canonical AMI (statements above).
  statement {
    sid       = "Ec2LaunchFromTemplateViaCloudFormation"
    effect    = "Allow"
    actions   = ["ec2:RunInstances"]
    resources = ["${local.oneclick_ec2_arn}:launch-template/*"]
    condition {
      test     = "ForAnyValue:StringEquals"
      variable = "aws:CalledVia"
      values   = ["cloudformation.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.oneclick_region]
    }
  }

  # The instance's network interface is untagged; association and disassociation name it too.
  statement {
    sid       = "Ec2AddressNetworkInterface"
    effect    = "Allow"
    actions   = ["ec2:AssociateAddress", "ec2:DisassociateAddress"]
    resources = ["${local.oneclick_ec2_arn}:network-interface/*"]
  }

  # ── IAM: the instance role and profile, on /alethia-oneclick/ only ──────────
  statement {
    sid    = "IamInstanceRoleOnPath"
    effect = "Allow"
    actions = [
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:GetRole",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:ListAttachedRolePolicies",
      "iam:ListRolePolicies",
      "iam:ListInstanceProfilesForRole",
      "iam:CreateInstanceProfile",
      "iam:DeleteInstanceProfile",
      "iam:GetInstanceProfile",
      "iam:TagInstanceProfile",
      "iam:UntagInstanceProfile",
      "iam:AddRoleToInstanceProfile",
      "iam:RemoveRoleFromInstanceProfile",
    ]
    resources = [
      "arn:aws:iam::${var.oneclick_account_id}:role${local.oneclick_iam_path}*",
      "arn:aws:iam::${var.oneclick_account_id}:instance-profile${local.oneclick_iam_path}*",
    ]
  }

  statement {
    sid       = "IamAttachOnlySsmCore"
    effect    = "Allow"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = ["arn:aws:iam::${var.oneclick_account_id}:role${local.oneclick_iam_path}*"]
    condition {
      test     = "ArnEquals"
      variable = "iam:PolicyARN"
      values   = [local.oneclick_ssm_policy]
    }
  }

  statement {
    sid       = "IamPassInstanceRoleToEc2"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["arn:aws:iam::${var.oneclick_account_id}:role${local.oneclick_iam_path}*"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ec2.amazonaws.com"]
    }
  }

  # verify-empty: `aws iam list-roles --path-prefix /alethia-oneclick/`. ListRoles takes no resource.
  statement {
    sid       = "IamListRoles"
    effect    = "Allow"
    actions   = ["iam:ListRoles"]
    resources = ["*"]
  }

  # ── SSM Run Command: AWS-RunShellScript on tagged instances ─────────────────
  statement {
    sid       = "SsmSendCommandDocument"
    effect    = "Allow"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ssm:${var.oneclick_region}::document/AWS-RunShellScript"]
  }

  statement {
    sid       = "SsmSendCommandTaggedInstance"
    effect    = "Allow"
    actions   = ["ssm:SendCommand"]
    resources = ["${local.oneclick_ec2_arn}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/${local.oneclick_tag_key}"
      values   = [local.oneclick_tag_value]
    }
  }

  statement {
    sid    = "SsmReadCommands"
    effect = "Allow"
    actions = [
      "ssm:GetCommandInvocation",
      "ssm:ListCommands",
      "ssm:ListCommandInvocations",
      "ssm:DescribeInstanceInformation",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.oneclick_region]
    }
  }
}

resource "aws_iam_role_policy" "oneclick_ci" {
  provider = aws.oneclick

  name   = "alethia-oneclick-ci"
  role   = aws_iam_role.oneclick_ci.id
  policy = data.aws_iam_policy_document.oneclick_ci.json
}

output "oneclick_ci_role_arn" {
  description = "Set as the AWS_ROLE_ARN variable of the app repo's `oneclick` GitHub environment (infra/github/environments.tf)."
  value       = aws_iam_role.oneclick_ci.arn
}

# ── Loud invariants (a `check` warns on the plan; see checks.tf's header) ──────
check "oneclick_trust_is_one_exact_environment_subject" {
  assert {
    condition = alltrue([
      can(regex("^repo:[^:*]+/[^:*]+:environment:[^:*]+$", local.oneclick_sub)),
      strcontains(data.aws_iam_policy_document.oneclick_trust.json, "sts.amazonaws.com"),
      !strcontains(data.aws_iam_policy_document.oneclick_trust.json, "StringLike"),
    ])
    error_message = "the one-click CI trust must be ONE exact repo:<owner>/<repo>:environment:<env> subject with StringEquals and aud=sts.amazonaws.com."
  }
}

check "oneclick_role_is_outside_the_path_it_manages" {
  assert {
    condition     = aws_iam_role.oneclick_ci.path != local.oneclick_iam_path
    error_message = "alethia-oneclick-ci must not live on ${local.oneclick_iam_path}: it would be able to delete and edit itself, and the workflow's verify-empty would never pass."
  }
}
