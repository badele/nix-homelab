terraform {
  # The provider comes from the devshell (nix, opentofu.withPlugins): no download.
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = ">= 0.123.0"
    }
  }

  # State and plans are encrypted client-side and committed (terraform.tfstate).
  # Passphrase: state_passphrase in secrets.sops.yaml, exported by env.sh.
  encryption {
    key_provider "pbkdf2" "main" {
      passphrase = var.state_passphrase
    }
    method "aes_gcm" "main" {
      keys = key_provider.pbkdf2.main
    }
    state {
      method   = method.aes_gcm.main
      enforced = true
    }
    plan {
      method   = method.aes_gcm.main
      enforced = true
    }
  }
}
