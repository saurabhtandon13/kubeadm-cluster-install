#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# kubeadm Cluster Reset Script (Local Master First -> Remote Workers as root)
# ==============================================================================
# Run this script on the Master node as root (or with sudo):
#   sudo ./reset-k8s.sh
# ==============================================================================

WORKER_NODES=("kubeworker")        # Add more worker hostnames/IPs separated by spaces if needed
SSH_USER="root"                    # Connect to worker nodes as root
CONTAINER_RUNTIME="containerd"     # Change to "crio" or "docker" if needed

if [ "$EUID" -ne 0 ]; then
  echo "Error: Please run this script as root or with sudo (e.g., sudo $0)"
  exit 1
fi

echo "============================================================"
echo "WARNING: This will permanently reset Kubernetes in order:"
echo "  1. Local master node: $(hostname)"
echo "  2. Remote worker(s) as ${SSH_USER}: ${WORKER_NODES[*]}"
echo "============================================================"
read -rp "Are you sure you want to continue? [y/N]: " confirm
if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
  echo "Aborted."
  exit 0
fi

# Define the reset routine as a reusable function
run_reset_commands() {
  local runtime="$1"
  set -euo pipefail

  echo ">>> [1/5] Running kubeadm reset on $(hostname)..."
  kubeadm reset -f

  echo ">>> [2/5] Cleaning up CNI configurations and virtual interfaces..."
  rm -rf /etc/cni/net.d/*
  for iface in cni0 flannel.1 weave cilium_host cilium_net; do
    if ip link show "$iface" &> /dev/null; then
      ip link set "$iface" down || true
      ip link delete "$iface" || true
      echo "    Removed virtual interface: $iface"
    fi
  done

  echo ">>> [3/5] Flushing iptables and IPVS rules..."
  iptables -F
  iptables -t nat -F
  iptables -t mangle -F
  iptables -X
  if command -v ipvsadm &> /dev/null; then
    ipvsadm --clear
    echo "    Cleared IPVS tables."
  fi

  echo ">>> [4/5] Removing kubeconfig files..."
  rm -rf /root/.kube "$HOME/.kube"

  echo ">>> [5/5] Restarting container runtime ($runtime)..."
  systemctl restart "$runtime"

  echo ">>> Reset complete on $(hostname)."
}

# ------------------------------------------------------------------------------
# Step 1: Reset Local Master Node First
# ------------------------------------------------------------------------------
echo "------------------------------------------------------------"
echo "Step 1: Resetting local master node: $(hostname)"
echo "------------------------------------------------------------"
run_reset_commands "$CONTAINER_RUNTIME"

# Clean up the invoking sudo user's ~/.kube directory on the master node (if run via sudo)
if [ -n "${SUDO_USER:-}" ]; then
  USER_HOME=$(getent passwd "$SUDO_USER" | cut -d: -f6)
  if [ -n "$USER_HOME" ] && [ -d "$USER_HOME/.kube" ]; then
    rm -rf "$USER_HOME/.kube"
    echo "    Removed $USER_HOME/.kube"
  fi
fi

# ------------------------------------------------------------------------------
# Step 2: SSH into Worker Node(s) as root and Execute Reset
# ------------------------------------------------------------------------------
for worker in "${WORKER_NODES[@]}"; do
  echo "------------------------------------------------------------"
  echo "Step 2: Connecting to worker node: $worker (as $SSH_USER)"
  echo "------------------------------------------------------------"
  ssh -t "${SSH_USER}@${worker}" "$(declare -f run_reset_commands); run_reset_commands '$CONTAINER_RUNTIME'"
done

echo "============================================================"
echo "Full cluster reset complete."
echo "============================================================"
