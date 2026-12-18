packer {
  required_plugins {
    amazon = {
      version = ">= 1.3.0"
      source  = "github.com/hashicorp/amazon"
    }
  }
}

variable "access_key" { type = string }
variable "secret_key" { type = string }

locals {
  run_script = "sed -i 's/\\r$//' {{ .Path }} && {{ .Vars }} sudo -E /bin/bash -x '{{ .Path }}'"
  timestamp  = formatdate("YYYYMMDD-hhmm", timestamp())
}

source "amazon-ebs" "airsonic_fedora" {
  access_key             = var.access_key
  secret_key             = var.secret_key
  region                 = "eu-north-1"
  skip_region_validation = true

  instance_type = "t3.small"
  ssh_username  = "fedora"

  source_ami_filter {
    filters = {
      name                = "Fedora-Cloud-Base-AmazonEC2.x86_64-44-*"
      architecture        = "x86_64"
      root-device-type    = "ebs"
      virtualization-type = "hvm"
    }
    owners      = ["125523088429"]
    most_recent = true
  }

  temporary_security_group_source_public_ip = true

  ami_name = "fedora44-airsonic-${local.timestamp}"
}

build {
  sources = ["source.amazon-ebs.airsonic_fedora"]

  provisioner "shell" {
    inline = ["sudo cloud-init status --wait || true"]
  }

  provisioner "shell" {
    script          = "${path.root}/files/01_install_deps.sh"
    execute_command = local.run_script
  }
  provisioner "shell" {
    script          = "${path.root}/files/02_install_java.sh"
    execute_command = local.run_script
  }
  provisioner "shell" {
    script          = "${path.root}/files/03_install_airsonic.sh"
    execute_command = local.run_script
  }
  provisioner "shell" {
    script          = "${path.root}/files/04_verify_build.sh"
    execute_command = local.run_script
  }

  provisioner "file" {
    source      = "${path.root}/files/05_airsonic_firstboot.sh"
    destination = "/tmp/05_airsonic_firstboot.sh"
  }
  provisioner "shell" {
    inline = [
      "sudo sed -i 's/\\r$//' /tmp/05_airsonic_firstboot.sh",
      "sudo install -D -m 0700 /tmp/05_airsonic_firstboot.sh /var/lib/cloud/scripts/per-instance/10-airsonic.sh",
      "sudo ls -al /var/lib/cloud/scripts/per-instance/",
      "rm -f /tmp/05_airsonic_firstboot.sh"
    ]
  }

  provisioner "shell" {
    inline = [
      "sudo rm -rf /tmp/airsonic-build /root/Airsonic_creds",
      "sudo rm -rf /var/cache/apt/archives/*.deb /var/lib/apt/lists/* /var/cache/dnf /var/cache/yum /var/cache/zypp",
      "sudo find /var/lib/cloud -mindepth 1 -maxdepth 1 ! -name scripts ! -name seed -exec rm -rf {} +",
      "sudo rm -f /etc/ssh/ssh_host_*",
      "sudo truncate -s 0 /etc/machine-id",
      "sudo find /var/log -type f -exec truncate -s 0 {} \\;",
      "rm -f ~/.ssh/authorized_keys",
      "export HISTSIZE=0 && sync"
    ]
  }
}
