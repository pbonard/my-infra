# for off-charging aws
kubectl get secret -n kube-system \
  -l sealedsecrets.bitnami.com/sealed-secrets-key \
  -o yaml > sealed-secrets-key.yaml

kubectl delete gateway cluster-gateway -n envoy-gateway-system

terraform destroy -target="module.cluster1"

# remove nat gateway
terraform apply -target="module.vpc"

# ariadne thread
terraform apply -target="module.vpc"

terraform apply

kubectl rollout restart deployment sealed-secrets-controller -n kube-system

kubectl get secret -n argocd argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d

# garage, do this before applying garage.yaml
kubectl create secret generic garage-admin-token \
-n garage \
--from-literal=admin-token="$(openssl rand -hex 32)"

# opensearch, do this before applying opensearch.yaml
kubectl create secret generic opensearch-backend-user \
-n opensearch \
--from-literal=OPENSEARCH_PASSWORD="$(openssl rand -hex 24)"

kubectl annotate secret opensearch-backend-user -n opensearch \
reflector.v1.k8s.emberstack.com/reflection-allowed="true" \
reflector.v1.k8s.emberstack.com/reflection-auto-enabled="true" \
reflector.v1.k8s.emberstack.com/reflection-allowed-namespaces="backend" \
--overwrite

# cassandra-room (cassandra-room-cluster.yaml). its operator has no public helm chart: install it from the chart in the
# cassandra-room repository (github.com/pbonard/cassandra-room, operator/charts/cassandra-room-operator), pinned to the
# image the cluster's nodes run
helm upgrade --install cassandra-room-operator ~/cassandra-room/operator/charts/cassandra-room-operator \
-n cassandra-room-system --create-namespace \
--set image.tag=sha-386ff44

kubectl create namespace cassandra-room

# the operator's own superuser: it creates the role from this secret, before applying cassandra-room-cluster.yaml
kubectl create secret generic cassandra-room-superuser \
-n cassandra-room \
--from-literal=username=cassandra-room-superuser \
--from-literal=password="$(openssl rand -hex 24)"

# the apps' login. they read k8ssandra-cluster-superuser (the my-server chart, K8SSANDRA_* in config-map.yaml), the
# name kept from k8ssandra, so the apps didn't change. reflector copies it to the namespaces whose apps log in with it
kubectl create secret generic k8ssandra-cluster-superuser \
-n cassandra-room \
--from-literal=username=k8ssandra-cluster-superuser \
--from-literal=password="$(openssl rand -hex 24)"

kubectl annotate secret k8ssandra-cluster-superuser -n cassandra-room \
reflector.v1.k8s.emberstack.com/reflection-allowed="true" \
reflector.v1.k8s.emberstack.com/reflection-auto-enabled="true" \
reflector.v1.k8s.emberstack.com/reflection-allowed-namespaces="backend,holidayfriend" \
--overwrite

kubectl apply -f cassandra-room-cluster.yaml
kubectl wait cassandraroomcluster/cassandra-room -n cassandra-room --for=jsonpath='{.status.phase}'=Ready --timeout=10m

# cqlsh: the image has none, and the node listens on its pod address only, so a port forward to the pod or the service
# is refused. forward to a relay pod in front of the service instead, and use a cqlsh of your own (delete the relay after)
kubectl run cql-relay -n cassandra-room --image=alpine/socat --restart=Never -- \
tcp-listen:9042,fork,reuseaddr tcp-connect:cassandra-room-dc1-service.cassandra-room.svc.cluster.local:9042
kubectl wait pod/cql-relay -n cassandra-room --for=condition=Ready
kubectl port-forward -n cassandra-room pod/cql-relay 9042 &

kubectl get configmap internal-root-ca-bundle -n backend -o jsonpath='{.data.ca\.crt}' > /tmp/cassandra-room-ca.crt
CASS_USERNAME=$(kubectl get secret cassandra-room-superuser -n cassandra-room -o=jsonpath='{.data.username}' | base64 --decode)
CASS_PASSWORD=$(kubectl get secret cassandra-room-superuser -n cassandra-room -o=jsonpath='{.data.password}' | base64 --decode)
APP_USERNAME=$(kubectl get secret k8ssandra-cluster-superuser -n cassandra-room -o=jsonpath='{.data.username}' | base64 --decode)
APP_PASSWORD=$(kubectl get secret k8ssandra-cluster-superuser -n cassandra-room -o=jsonpath='{.data.password}' | base64 --decode)
CQL="cqlsh --ssl 127.0.0.1 9042 -u $CASS_USERNAME -p $CASS_PASSWORD"
export SSL_CERTFILE=/tmp/cassandra-room-ca.crt SSL_VALIDATE=false
$CQL -e "CREATE ROLE IF NOT EXISTS \"$APP_USERNAME\" WITH PASSWORD = '$APP_PASSWORD' AND SUPERUSER = true AND LOGIN = true;"
# cassandramigrate in my-server creates the keyspaces too, when there is data to bring over
$CQL -e "CREATE KEYSPACE IF NOT EXISTS production WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 1};"
# holidayfriend keeps its members apart from the mobile app in its own keyspace
$CQL -e "CREATE KEYSPACE IF NOT EXISTS holidayfriend WITH replication = {'class': 'NetworkTopologyStrategy', 'dc1': 1};"

kill %1
kubectl delete pod cql-relay -n cassandra-room
