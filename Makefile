# Makefile for OpenGIN Setup on Self-Hosted Kubernetes (k3d)

CLUSTER_NAME := openchoreo
KUBECTL := kubectl
HELM := helm
K3D := k3d

.PHONY: all check-prereqs cluster cert-manager control-plane data-plane build-plane observability-plane verify clean

all: check-prereqs cluster cert-manager control-plane data-plane build-plane observability-plane verify

check-prereqs:
	@echo "Checking prerequisites..."
	@which $(K3D) > /dev/null || (echo "k3d not found. Please install it."; exit 1)
	@which $(KUBECTL) > /dev/null || (echo "kubectl not found. Please install it."; exit 1)
	@which $(HELM) > /dev/null || (echo "helm not found. Please install it."; exit 1)
	@docker info > /dev/null || (echo "Docker is not running or not accessible."; exit 1)
	@echo "All prerequisites met."

cluster:
	@echo "Creating k3d cluster..."
	K3D_FIX_DNS=0 curl -s https://raw.githubusercontent.com/openchoreo/openchoreo/main/install/k3d/single-cluster/config.yaml | $(K3D) cluster create --config=- || echo "Cluster might already exist"
	@$(KUBECTL) config use-context k3d-$(CLUSTER_NAME)

cert-manager:
	@echo "Installing cert-manager..."
	$(HELM) upgrade --install cert-manager oci://quay.io/jetstack/charts/cert-manager \
		--namespace cert-manager \
		--create-namespace \
		--set crds.enabled=true
	@echo "Waiting for cert-manager..."
	$(KUBECTL) wait --for=condition=available deployment/cert-manager -n cert-manager --timeout=120s

control-plane:
	@echo "Installing Control Plane..."
	$(HELM) upgrade --install openchoreo-control-plane oci://ghcr.io/openchoreo/helm-charts/openchoreo-control-plane \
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
		--set thunder.configuration.gateClient.scheme="http"
	@echo "Waiting for Control Plane..."
	$(KUBECTL) wait -n openchoreo-control-plane --for=condition=available --timeout=300s deployment --all
	# Job waiting might fail if jobs are already cleaned up, so we suppress error or ignore
	-$(KUBECTL) wait -n openchoreo-control-plane --for=condition=complete job --all

data-plane:
	@echo "Installing Data Plane..."
	$(HELM) upgrade --install openchoreo-data-plane oci://ghcr.io/openchoreo/helm-charts/openchoreo-data-plane \
		--version 0.0.0-latest-dev \
		--namespace openchoreo-data-plane \
		--create-namespace \
		--set gateway.httpPort=19080 \
		--set gateway.httpsPort=19443 \
		--set external-secrets.enabled=true \
		--set gateway.envoy.mountTmpVolume=true
	@echo "Creating Gateway TLS Certificate..."
	$(KUBECTL) apply -f k8s/gateway-tls.yaml
	@echo "Registering Data Plane..."
	@sleep 10 # Give a moment for the secret to be created
	@CA_CERT=$$($(KUBECTL) get secret cluster-agent-tls -n openchoreo-data-plane -o go-template='{{index .data "ca.crt" | base64decode}}' | sed 's/^/        /') && \
	CA_CERT="$$CA_CERT" perl -pe 's/PLACEHOLDER_CA_CERT/$$ENV{CA_CERT}/' k8s/dataplane.yaml | $(KUBECTL) apply -f -
	@echo "Data Plane registered."

build-plane:
	@echo "Installing Build Plane..."
	$(HELM) upgrade --install openchoreo-build-plane oci://ghcr.io/openchoreo/helm-charts/openchoreo-build-plane \
		--version 0.0.0-latest-dev \
		--namespace openchoreo-build-plane \
		--create-namespace \
		--set external-secrets.enabled=false \
		--set global.defaultResources.registry.endpoint=host.k3d.internal:10082 \
		--set registry.service.type=LoadBalancer \
		--set registry.service.port=10082
	@echo "Registering Build Plane..."
	@sleep 10
	@CA_CERT=$$($(KUBECTL) get secret cluster-agent-tls -n openchoreo-build-plane -o go-template='{{index .data "ca.crt" | base64decode}}' | sed 's/^/        /') && \
	CA_CERT="$$CA_CERT" perl -pe 's/PLACEHOLDER_CA_CERT/$$ENV{CA_CERT}/' k8s/buildplane.yaml | $(KUBECTL) apply -f -
	@echo "Build Plane registered."

observability-plane:
	@echo "Installing Observability Plane..."
	$(HELM) upgrade --install openchoreo-observability-plane oci://ghcr.io/openchoreo/helm-charts/openchoreo-observability-plane \
		--version 0.0.0-latest-dev \
		--namespace openchoreo-observability-plane \
		--create-namespace \
		--set openSearch.enabled=true \
		--set openSearchCluster.enabled=false \
		--set security.oidc.jwksUrl="http://thunder-service.openchoreo-control-plane.svc.cluster.local:8090/oauth2/jwks" \
		--set external-secrets.enabled=false \
		--timeout 10m
	@echo "Registering Observability Plane..."
	@sleep 10
	@CA_CERT=$$($(KUBECTL) get secret cluster-agent-tls -n openchoreo-observability-plane -o go-template='{{index .data "ca.crt" | base64decode}}' | sed 's/^/        /') && \
	CA_CERT="$$CA_CERT" perl -pe 's/PLACEHOLDER_CA_CERT/$$ENV{CA_CERT}/' k8s/observabilityplane.yaml | $(KUBECTL) apply -f -
	@echo "Linking Data Plane and Build Plane to Observability Plane..."
	$(KUBECTL) patch dataplane default -n default --type merge -p '{"spec":{"observabilityPlaneRef":"default"}}'
	$(KUBECTL) patch buildplane default -n default --type merge -p '{"spec":{"observabilityPlaneRef":"default"}}'

verify:
	@echo "Verifying setup..."
	@echo ">>> Dataplanes:"
	$(KUBECTL) get dataplane -n default
	@echo ">>> Buildplanes:"
	$(KUBECTL) get buildplane -n default
	@echo ">>> Observabilityplanes:"
	$(KUBECTL) get observabilityplane -n default
	@echo ">>> Access OpenGIN at http://openchoreo.localhost:8080 (admin@openchoreo.dev / Admin@123)"

clean:
	@echo "Deleting cluster..."
	$(K3D) cluster delete $(CLUSTER_NAME)
