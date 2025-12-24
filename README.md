# OpenGIN-OpenChoreo
OpenGIN Deployment and Automation with OpenChoreo

## Local Development Setup

We provide a `Makefile` to automate the setup of OpenGIN on a local self-hosted Kubernetes cluster using `k3d`.

### Prerequisites
Ensure you have the following installed:
- [k3d](https://k3d.io/)
- [kubectl](https://kubernetes.io/docs/tasks/tools/)
- [helm](https://helm.sh/docs/intro/install/)
- [docker](https://docs.docker.com/get-docker/)

### Quick Start
To set up the full OpenGIN stack (Control Plane, Data Plane, Build Plane, Observability Plane) on a new k3d cluster:

```bash
make all
```

This command will:
1. Create a k3d cluster.
2. Install `cert-manager`.
3. Deploy all OpenGIN planes.
4. Effectively automate the registration of planes with the Control Plane.

### Verification
After the setup is complete, verify the status of the planes:

```bash
make verify
```

### Accessing the Dashboard
- **URL**: [http://openchoreo.localhost:8080](http://openchoreo.localhost:8080)
- **Default Credentials**:
  - Username: `admin@openchoreo.dev`
  - Password: `Admin@123`

### Cleanup
To tear down the local cluster:

```bash
make clean
```
