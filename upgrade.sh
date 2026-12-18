#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# kubeadm Cluster Patch Upgrade Script (1.37.1 -> 1.37.2)
# ==============================================================================
# Run on the Master node as root (or with sudo):
#   sudo ./upgrade-k8s.sh
# ==============================================================================

TARGET_VERSION="1.37.2"
PKG_VERSION="1.37.2-1.1"           # Standard pkgs.k8s.io Debian/Ubuntu package suffix
WORKER_NODES=("kubeworker")        # Add more worker hostnames/IPs separated by spaces if needed
SSH_USER="root"                    # Connect to worker nodes as root
KUBECONFIG_PATH="/etc/kubernetes/admin.conf"

if [ "$EUID" -ne 0 ]; then
  echo "Error: Please run this script as root or with sudo (e.g., sudo $0)"
  exit 1
fi

export KUBECONFIG="$KUBECONFIG_PATH"
MASTER_NODE=$(hostname)

echo "============================================================"
echo "Kubernetes Cluster Upgrade Plan: 1.37.1 -> ${TARGET_VERSION}"
echo "  1. Master node: ${MASTER_NODE}"
echo "  2. Worker node(s) as ${SSH_USER}: ${WORKER_NODES[*]}"
echo "============================================================"
read -rp "Proceed with upgrade? [y/N]: " confirm
if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
  echo "Aborted."
  exit 0
fi

# Helper function to unhold, install specific package version, and re-hold
upgrade_packages() {
  local pkg_ver="$1"
  shift
  local packages=("$@")

  apt-mark unhold "${packages[@]}"
  apt-get update -qq
  apt-get install -y --allow-change-held-packages "${packages[@]/%/=$pkg_ver}"
  apt-mark hold "${packages[@]}"
}

# ------------------------------------------------------------------------------
# Step 1: Upgrade Local Master (Control-Plane) Node
# ------------------------------------------------------------------------------
echo "------------------------------------------------------------"
echo "Step 1: Upgrading Master Node (${MASTER_NODE}) to ${TARGET_VERSION}"
echo "------------------------------------------------------------"

echo ">>> [1/5] Upgrading kubeadm on ${MASTER_NODE}..."
upgrade_packages "$PKG_VERSION" kubeadm
kubeadm version

echo ">>> [2/5] Running kubeadm upgrade plan & apply..."
kubeadm upgrade plan "v${TARGET_VERSION}"
kubeadm upgrade apply "v${TARGET_VERSION}" -y

echo ">>> [3/5] Draining master node ${MASTER_NODE}..."
kubectl drain "$MASTER_NODE" --ignore-daemonsets --delete-emptydir-data

echo ">>> [4/5] Upgrading kubelet and kubectl on ${MASTER_NODE}..."
upgrade_packages "$PKG_VERSION" kubelet kubectl
systemctl daemon-reload
systemctl restart kubelet

echo ">>> [5/5] Uncordoning master node ${MASTER_NODE}..."
kubectl uncordon "$MASTER_NODE"
echo ">>> Master node ${MASTER_NODE} upgraded successfully."

# ------------------------------------------------------------------------------
# Step 2: Upgrade Remote Worker Node(s) via SSH as root
# ------------------------------------------------------------------------------
for worker in "${WORKER_NODES[@]}"; do
  echo "------------------------------------------------------------"
  echo "Step 2: Upgrading Worker Node (${worker}) to ${TARGET_VERSION}"
  echo "------------------------------------------------------------"

  echo ">>> [1/4] Draining worker node ${worker} from master..."
  kubectl drain "$worker" --ignore-daemonsets --delete-emptydir-data

  echo ">>> [2/4] Upgrading kubeadm, kubelet, and kubectl on ${worker}..."
  ssh -t "${SSH_USER}@${worker}" "
    set -euo pipefail
    apt-mark unhold kubeadm kubelet kubectl
    apt-get update -qq
    apt-get install -y --allow-change-held-packages kubeadm=${PKG_VERSION}
    apt-mark hold kubeadm

    echo '>>> Running kubeadm upgrade node on ${worker}...'
    kubeadm upgrade node

    apt-get install -y --allow-change-held-packages kubelet=${PKG_VERSION} kubectl=${PKG_VERSION}
    apt-mark hold kubelet kubectl

    systemctl daemon-reload
    systemctl restart kubelet
  "

  echo ">>> [3/4] Uncordoning worker node ${worker}..."
  kubectl uncordon "$worker"

  echo ">>> [4/4] Worker node ${worker} upgraded successfully."
done

# ------------------------------------------------------------------------------
# Step 3: Verify Cluster Status
# ------------------------------------------------------------------------------
echo "============================================================"
echo "Upgrade Complete! Verifying node versions:"
echo "============================================================"
kubectl get nodes -o wide
