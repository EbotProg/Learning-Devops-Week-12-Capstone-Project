#!/usr/bin/env bash
# Installs terraform, kubectl and helm into ~/bin (CloudShell keeps $HOME between
# sessions; /usr/local/bin is wiped). Skips anything already installed.
set -euo pipefail
mkdir -p "$HOME/bin"
grep -q 'HOME/bin' "$HOME/.bashrc" || echo 'export PATH="$HOME/bin:$PATH"' >> "$HOME/.bashrc"
export PATH="$HOME/bin:$PATH"
cd /tmp

if ! command -v terraform >/dev/null; then
  echo "== terraform"
  TFV=$(curl -s https://checkpoint-api.hashicorp.com/v1/check/terraform | jq -r .current_version)
  curl -sSLo tf.zip "https://releases.hashicorp.com/terraform/${TFV}/terraform_${TFV}_linux_amd64.zip"
  unzip -oq tf.zip terraform -d "$HOME/bin" && rm -f tf.zip
fi

if ! command -v kubectl >/dev/null; then
  echo "== kubectl"
  KVER=$(curl -sSL https://dl.k8s.io/release/stable.txt)
  curl -sSLo kubectl "https://dl.k8s.io/release/${KVER}/bin/linux/amd64/kubectl"
  install -m 0755 kubectl "$HOME/bin/kubectl" && rm -f kubectl
fi

if ! command -v helm >/dev/null; then
  echo "== helm"
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 -o get_helm.sh
  HELM_INSTALL_DIR="$HOME/bin" USE_SUDO=false bash get_helm.sh && rm -f get_helm.sh
fi

# Terraform provider downloads are large; keep one shared copy outside the repo
mkdir -p /tmp/tf-plugin-cache
grep -q TF_PLUGIN_CACHE_DIR "$HOME/.bashrc" || echo 'export TF_PLUGIN_CACHE_DIR=/tmp/tf-plugin-cache' >> "$HOME/.bashrc"

echo; terraform version | head -1; kubectl version --client | head -1; helm version --short
echo "Done. Run: source ~/.bashrc"
