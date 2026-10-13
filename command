kubeadm init --config=kubeadm-cluster-install.yaml

helm install cilium <path of cilium> -n kube-system

kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.1/standard-install.yaml
