.PHONY: all verify init create-cluster install-cert-manager setup-control-plane setup-data-plane setup-build-plane setup-observability-plane clean

all: verify init create-cluster install-cert-manager setup-control-plane setup-data-plane setup-build-plane setup-observability-plane

verify:
	@echo "Verifying tools..."
	@docker --version && docker info > /dev/null
	@k3d --version
	@kubectl version --client
	@helm version --short
	@colima version
	@echo "All tools verified."
	@sleep 2; say "Tools verification complete"; osascript -e 'display notification "Tools verified" with title "Makefile"'

init:
	@echo "Initializing Colima..."
	@colima start --vm-type=vz --vz-rosetta --cpu 4 --memory 8
	@sleep 2; say "Colima initialization complete"; osascript -e 'display notification "Colima initialized" with title "Makefile"'

create-cluster:
	@echo "Creating k3d cluster..."
	@curl -s https://raw.githubusercontent.com/openchoreo/openchoreo/main/install/k3d/single-cluster/config.yaml | k3d cluster create --config=- --k3s-arg "--disable=traefik@server:0"
	@sleep 2; say "Cluster creation complete"; osascript -e 'display notification "Cluster created" with title "Makefile"'

clean:
	@echo "Cleaning up..."
	@echo "Uninstalling Helm charts..."
	@helm uninstall openchoreo-observability-plane -n openchoreo-observability-plane 2>/dev/null || true
	@helm uninstall openchoreo-build-plane -n openchoreo-build-plane 2>/dev/null || true
	@helm uninstall openchoreo-data-plane -n openchoreo-data-plane 2>/dev/null || true
	@helm uninstall openchoreo-control-plane -n openchoreo-control-plane 2>/dev/null || true
	@helm uninstall cert-manager -n cert-manager 2>/dev/null || true
	@echo "Deleting Kubernetes resources..."
	@kubectl delete dataplane default -n default 2>/dev/null || true
	@kubectl delete buildplane default -n default 2>/dev/null || true
	@kubectl delete observabilityplane default -n default 2>/dev/null || true
	@kubectl delete namespace openchoreo-control-plane openchoreo-data-plane openchoreo-build-plane openchoreo-observability-plane cert-manager 2>/dev/null || true
	@echo "Deleting k3d cluster..."
	@k3d cluster delete openchoreo 2>/dev/null || true
	@echo "Cleanup complete."
	@sleep 2; say "Cleanup complete"; osascript -e 'display notification "Cleanup complete" with title "Makefile"'

install-cert-manager:
	@echo "Installing cert-manager..."
	@helm upgrade --install cert-manager oci://quay.io/jetstack/charts/cert-manager \
		--namespace cert-manager \
		--create-namespace \
		--set crds.enabled=true
	@kubectl wait --for=condition=available deployment/cert-manager -n cert-manager --timeout=120s
	@sleep 2; say "Cert manager installation complete"; osascript -e 'display notification "Cert Manager installed" with title "Makefile"'

setup-control-plane:
	@echo "Setting up control plane..."
	@helm upgrade --install openchoreo-control-plane oci://ghcr.io/openchoreo/helm-charts/openchoreo-control-plane \
		--version 0.0.0-latest-dev \
		--namespace openchoreo-control-plane \
		--create-namespace \
		--set global.baseDomain=openchoreo.localhost \
		--set global.port=":8080" \
		--set traefik.ports.web.exposedPort=8080 \
		--set traefik.ports.websecure.exposedPort=8443 \
		--set thunder.configuration.server.publicUrl=http://thunder.openchoreo.localhost:8080 \
		--set thunder.configuration.gateClient.hostname=thunder.openchoreo.localhost \
		--set thunder.configuration.gateClient.port=8080 \
		--set thunder.configuration.gateClient.scheme="http" || \
		(echo "Initial installation failed (likely webhook race condition). Waiting 30s for pods to start before retrying..." && \
		sleep 30 && \
		helm upgrade --install openchoreo-control-plane oci://ghcr.io/openchoreo/helm-charts/openchoreo-control-plane \
		--version 0.0.0-latest-dev \
		--namespace openchoreo-control-plane \
		--create-namespace \
		--set global.baseDomain=openchoreo.localhost \
		--set global.port=":8080" \
		--set traefik.ports.web.exposedPort=8080 \
		--set traefik.ports.websecure.exposedPort=8443 \
		--set thunder.configuration.server.publicUrl=http://thunder.openchoreo.localhost:8080 \
		--set thunder.configuration.gateClient.hostname=thunder.openchoreo.localhost \
		--set thunder.configuration.gateClient.port=8080 \
		--set thunder.configuration.gateClient.scheme="http")
	@kubectl wait -n openchoreo-control-plane --for=condition=available --timeout=300s deployment --all
	@kubectl wait -n openchoreo-control-plane --for=condition=complete  job --all
	@sleep 2; say "Control plane setup complete"; osascript -e 'display notification "Control Plane setup complete" with title "Makefile"'

setup-data-plane:
	@echo "Setting up data plane..."
	@helm upgrade --install openchoreo-data-plane oci://ghcr.io/openchoreo/helm-charts/openchoreo-data-plane \
		--version 0.0.0-latest-dev \
		--namespace openchoreo-data-plane \
		--create-namespace \
		--set gateway.httpPort=19080 \
		--set gateway.httpsPort=19443 \
		--set external-secrets.enabled=true \
		--set gateway.envoy.mountTmpVolume=true
	@echo "Applying gateway certificates..."
	@kubectl apply -f k8s/gateway-certificate.yaml
	@echo "Injecting CA cert and applying data plane..."
	@kubectl wait --for=condition=ready certificate/openchoreo-cluster-agent-tls -n openchoreo-data-plane --timeout=120s || true
	@export CA_CERT=$$(kubectl get secret cluster-agent-tls -n openchoreo-data-plane -o jsonpath='{.data.ca\.crt}' | base64 -d | sed 's/^/        /') && \
	perl -pe 's/.*CA_CERT_PLACEHOLDER.*/$$ENV{CA_CERT}/' k8s/dataplane.yaml | kubectl apply -f -
	@echo "Verifying data plane..."
	@kubectl get dataplane -n default
	@kubectl logs -n openchoreo-data-plane -l app=cluster-agent --tail=10
	@sleep 2; say "Data plane setup complete"; osascript -e 'display notification "Data Plane setup complete" with title "Makefile"'

setup-build-plane:
	@echo "Setting up build plane..."
	@helm upgrade --install openchoreo-build-plane oci://ghcr.io/openchoreo/helm-charts/openchoreo-build-plane \
		--version 0.0.0-latest-dev \
		--namespace openchoreo-build-plane \
		--create-namespace \
		--set external-secrets.enabled=false \
		--set global.defaultResources.registry.endpoint=host.k3d.internal:10082 \
		--set registry.service.type=LoadBalancer
	@echo "Injecting CA cert and applying build plane..."
	@kubectl wait --for=condition=ready certificate/openchoreo-cluster-agent-tls -n openchoreo-build-plane --timeout=120s || true
	@export BP_CA_CERT=$$(kubectl get secret cluster-agent-tls -n openchoreo-build-plane -o jsonpath='{.data.ca\.crt}' | base64 -d | sed 's/^/        /') && \
	perl -pe 's/.*CA_CERT_PLACEHOLDER.*/$$ENV{BP_CA_CERT}/' k8s/buildplane.yaml | kubectl apply -f -
	@echo "Verifying build plane..."
	@sleep 5
	@kubectl get buildplane -n default
	@kubectl logs -n openchoreo-build-plane -l app=cluster-agent --tail=10
	@sleep 2; say "Build plane setup complete"; osascript -e 'display notification "Build Plane setup complete" with title "Makefile"'

setup-observability-plane:
	@echo "Setting up observability plane..."
	@helm upgrade --install openchoreo-observability-plane oci://ghcr.io/openchoreo/helm-charts/openchoreo-observability-plane \
		--version 0.0.0-latest-dev \
		--namespace openchoreo-observability-plane \
		--create-namespace \
		--set openSearch.enabled=true \
		--set openSearchCluster.enabled=false \
		--set security.oidc.jwksUrl="http://thunder-service.openchoreo-control-plane.svc.cluster.local:8090/oauth2/jwks" \
		--set external-secrets.enabled=false \
		--timeout 10m
	@echo "Injecting CA cert and applying observability plane..."
	@kubectl wait --for=condition=ready certificate/openchoreo-cluster-agent-tls -n openchoreo-observability-plane --timeout=120s || true
	@export OP_CA_CERT=$$(kubectl get secret cluster-agent-tls -n openchoreo-observability-plane -o jsonpath='{.data.ca\.crt}' | base64 -d | sed 's/^/        /') && \
	perl -pe 's/.*CA_CERT_PLACEHOLDER.*/$$ENV{OP_CA_CERT}/' k8s/observabilityplane.yaml | kubectl apply -f -
	@echo "Linking planes to observability..."
	@kubectl patch dataplane default -n default --type merge -p '{"spec":{"observabilityPlaneRef":"default"}}'
	@kubectl patch buildplane default -n default --type merge -p '{"spec":{"observabilityPlaneRef":"default"}}'
	@echo "Verifying observability plane..."
	@sleep 5
	@kubectl get observabilityplane -n default
	@kubectl logs -n openchoreo-observability-plane -l app=cluster-agent --tail=10
	@sleep 2; say "Observability plane setup complete"; osascript -e 'display notification "Observability Plane setup complete" with title "Makefile"'
