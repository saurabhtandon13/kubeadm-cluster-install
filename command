kubeadm init --config=kubeadm-cluster-install.yaml

helm install cilium cilium/cilium -f <path of file>  -n kube-system

kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.3/standard-install.yaml

helm show values cilium/cilium

helm get manifests cilium -n kube-system


to check the node ipam addresses defined login into the agent which is running on that NODe

# cilium-dbg status --all-addresses




