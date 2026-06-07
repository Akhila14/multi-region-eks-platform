#!/bin/bash
set -ex

# Bootstrap the EKS node to join the cluster
/etc/eks/bootstrap.sh ${cluster_name} \
  --b64-cluster-ca "$(aws eks describe-cluster --name ${cluster_name} --region ${region} --query 'cluster.certificateAuthority.data' --output text)" \
  --apiserver-endpoint "$(aws eks describe-cluster --name ${cluster_name} --region ${region} --query 'cluster.endpoint' --output text)" \
  --kubelet-extra-args '--node-labels=node.kubernetes.io/lifecycle=spot --register-with-taints=workload-type=batch:NoSchedule'

# Install SSM agent (already included in EKS-optimized AMI, but ensure it's running)
systemctl enable amazon-ssm-agent
systemctl start amazon-ssm-agent
