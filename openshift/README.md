# Phase 3 — Parcel Tracking on OpenShift

Phase 2 runs React/Vite behind Nginx, a Go/Gin API, and MySQL 8.4 in Podman Compose. The frontend requests relative `/api/v1` URLs and proxies them to the API. The API runs the Goose SQL migrations at startup and reads the MySQL password and JWT signing key from files.

OpenShift runs one replica per component. The Source-to-Image frontend uses a small Node server to serve the same Vite output and proxy the same URLs. The Phase 2 Containerfile still uses Nginx. Only the frontend Service has a Route.

```mermaid
flowchart LR
    Browser -->|HTTPS| Route["Edge Route • frontend"]
    Route --> FrontSvc["ClusterIP • frontend:8080"]
    FrontSvc --> FrontPod["React / Node Pod"]
    FrontPod --> BackSvc["ClusterIP • backend:8082"]
    BackSvc --> BackPod["Go / Goose Pod"]
    BackPod --> DbSvc["ClusterIP • mysql:3306"]
    DbSvc --> DbPod["MySQL 8.4 Pod"]
    DbPod --> PVC["mysql-data PVC • 1 GiB"]
```

Each Service has stable project DNS. The frontend uses `backend:8082` and Go and Goose use `mysql:3306`. The Route terminates HTTPS and redirects HTTP to HTTPS. The router sets the forwarded headers and the proxy preserves the browser Host and Origin. The deployment registers the generated `https://` origin in the backend's CORS and cookie-authenticated write allowlist. The backend sets a Secure, HttpOnly, SameSite=Lax session cookie on OpenShift. The cookie setting defaults to the original behavior for local HTTP.

MySQL uses Red Hat's `registry.redhat.io/rhel9/mysql-84:1` image. It keeps the same MySQL 8.4 release series as Phase 2 and supports OpenShift's assigned UID. Its persistent directory is `/var/lib/mysql/data`. The same Goose SQL initializes and seeds a fresh database. The backend runs Goose before opening its HTTP port, and its `/health` endpoint checks MySQL. The deployment mounts only the needed Secret keys at `/var/run/tools-secrets` and points the existing file-based settings there. The Sandbox did not expose those files under the original Compose mount path `/run/secrets`. When the demo password file is configured, the backend updates the five seeded account hashes that still match the public Phase 2 fixture. This gives the evaluator access to demo accounts using a generated password and preserves passwords already changed. [Red Hat MySQL image](https://catalog.redhat.com/en/software/containers/rhel9/mysql-84/673b30589b74e2dd54eba267) · [MySQL image usage](https://github.com/sclorg/mysql-container/blob/master/8.4/root/usr/share/container-scripts/mysql/README.md)

## Prerequisites

Use a Red Hat Developer Sandbox project with BuildConfigs, ImageStreams, an integrated registry, dynamic PVC provisioning, Routes, and Tekton v1 for the Pipeline. Install `oc`, Git, Bash, OpenSSL, and curl. The local archive also uses standard GNU tar and sort.

In the OpenShift web console, use your profile menu and **Copy login command**, and run the copied command in your terminal. Use the OpenShift-provided login flow for the token and keep it out of files and the recording.

```bash
oc version --client
oc whoami
oc projects
oc project YOUR_ASSIGNED_PROJECT
oc get resourcequota,limitrange
oc get storageclass
oc get istag nodejs:22-ubi9 -n openshift
oc api-resources --api-group=tekton.dev
```

The observed project permitted BuildConfigs, Docker and Source strategy builds, ImageStreams, PVCs, Routes, and Tekton v1 PipelineRuns. Its build and deployment quota each allowed 3 requested CPUs. The memory request ceilings were 14 GiB for builds and 30 GiB for deployments. The storage request ceiling was 80 GiB over at most ten claims. The cluster's default `gp3` storage class binds on the first consumer. Check the quota in your own project before deploying. Sandbox access lasts 30 days and inactive applications can hibernate. Check the Route shortly before recording and submission. [Red Hat Developer Sandbox FAQ](https://developers.redhat.com/developer-sandbox/FAQ)

## Deploy with the script

From the repository root, after confirming the selected project:

```bash
bash openshift/deploy.sh
```

This builds the current working tree as binary input. After the Phase 3 commit is on GitHub, an optional full SHA makes the two BuildConfigs fetch the same GitHub revision:

```bash
bash openshift/deploy.sh "$(git rev-parse HEAD)"
```

The script checks permissions, preserves an existing Secret and PVC, applies the resources, waits for MySQL, builds both images, and applies the application manifests with the exact resulting digests. It checks both health endpoints through the Route and prints the URL. Run builds and deployment workflows one at a time to keep the observed rollout attributable to your run. To view the Route later:

```bash
oc get routes
oc describe route frontend
oc get route frontend -o jsonpath='https://{.spec.host}{"\n"}'
```

## Deploy manually

```bash
bash openshift/secrets.sh
oc apply -f openshift/configmap.yaml -f openshift/mysql.yaml
oc rollout status deployment/mysql --timeout=7m
oc apply -f openshift/builds.yaml -f openshift/s2i.yaml

# Set revision to a GitHub commit that contains the Phase 3 files.
revision=$(git rev-parse HEAD)
oc start-build backend --commit="$revision" --follow
oc start-build frontend-s2i --commit="$revision" --follow

# Before publishing the commit, use these binary builds instead.
# bash openshift/source-archive.sh /tmp/tools3-source.tar.gz
# oc start-build backend --from-archive=/tmp/tools3-source.tar.gz --follow
# oc start-build frontend-s2i --from-archive=/tmp/tools3-source.tar.gz --follow

oc get builds,imagestreams
oc apply -f openshift/route.yaml
host=$(oc get route frontend -o jsonpath='{.spec.host}')
oc set data configmap/tools-config FRONTEND_ORIGINS="https://$host"
oc apply -f openshift/backend.yaml -f openshift/frontend.yaml
# Substitute the names printed by the two start-build commands.
backend_build=backend-1
frontend_build=frontend-s2i-1
for component in backend frontend; do
  if [ "$component" = backend ]; then build=$backend_build; else build=$frontend_build; fi
  digest=$(oc get build "$build" -o jsonpath='{.status.output.to.imageDigest}')
  repository=$(oc get is "$component" -o jsonpath='{.status.dockerImageRepository}')
  test -n "$digest" && test -n "$repository" || exit 1
  oc set image "deployment/$component" "$component=$repository@$digest"
  oc rollout status "deployment/$component" --timeout=5m
done
curl -fsS "https://$host/healthz"
curl -fsS "https://$host/health"
```

`secrets.sh` creates `tools-secrets` using OpenSSL and temporary files readable only by your account. It validates an existing Secret without printing values. If the PVC remains but the Secret is missing, restore the original Secret before reuse. For a private admin or courier demo, retrieve the `tools_demo_password` key from the project Secret outside the recording and use it with `admin1@tracking.test` or `courier1@tracking.test`. A courier or admin demo is optional. A new customer account can register, sign in, and create a shipment through the public site.

### Declarative and imperative commands

`oc apply -f` reconciles the desired state defined in version-controlled YAML. Imperative commands request a particular action directly. These examples show the equivalent primitives without creating duplicate resources. Use the manifests for the real deployment because probes, mounts, environment, resources, selectors, PVC, and rollout configuration span multiple fields and objects.

```bash
oc create deployment backend --image=IMAGE --replicas=1 --dry-run=client -o yaml
oc expose deployment backend --port=8082 --target-port=8082 --dry-run=client -o yaml
oc expose deployment frontend --port=8080 --target-port=8080 --dry-run=client -o yaml
oc expose service frontend --dry-run=client -o yaml
oc create route edge frontend --service=frontend --port=http \
  --insecure-policy=Redirect --dry-run=client -o yaml
```

`oc expose pod POD` creates a Service selecting a Pod by label. `oc expose deployment DEPLOYMENT` creates a Service for the Pods selected by the Deployment. `oc expose service SERVICE` creates a Route to a Service. For a generic edge Route, remove the dry-run flags from `oc create route edge`. The project's Route YAML also configures the router to replace forwarded headers.

## Objects and YAML

| Object | Its role in this project |
| --- | --- |
| Pod | The smallest scheduled unit. Each application Pod runs one container. |
| Deployment | Declares the desired image, Pod template, replica count, and update strategy. |
| ReplicaSet | A Deployment owns ReplicaSets. Each ReplicaSet keeps the desired number of Pods from one template running. |
| Service | Gives matching Pods a stable DNS name and a virtual IP. All three Services use ClusterIP. |
| Route | Gives the frontend Service a public URL and terminates TLS. |
| ConfigMap | Supplies database host, schema and user, port, runtime mode, cookie setting, and the generated frontend origin. |
| Secret | Holds database passwords, the JWT signing key, and the demo password. |
| PersistentVolumeClaim | Requests 1 GiB of storage that MySQL mounts and can reuse after Pod replacement. |
| ImageStream | Tracks the registry references for `backend:latest` and `frontend:latest`. |
| BuildConfig | Defines the source, strategy, resources, and destination of each image build. Starting a build creates a Build object. |
| Task | Declares container steps and their inputs and outputs. The Pipeline reuses one build Task and defines its deployment Task inline. |
| Pipeline | Orders the tasks and passes the two build image results to deployment. |
| PipelineRun | Starts one execution of the Pipeline. Tekton records each execution of a Task as a TaskRun. |
| ServiceAccount, Role, RoleBinding | Give Pipeline Pods the project permissions to start the two builds, read their results, patch the two Deployments, and read the frontend Route. |

`apiVersion` selects an API group and version, `kind` identifies the object type, `metadata` names and labels the object, and `spec` declares its desired settings. ConfigMaps put their key/value pairs under `data`.

In a Deployment, `replicas` is the desired Pod count. `template` describes each new Pod. `template.metadata.labels` must match the Deployment selector. For example, the `backend` Deployment and Service both select `app: backend`. The Deployment owns a ReplicaSet, which in turn owns the Pods. The Service sends traffic to the ready Pods carrying that label.

`containers` declares the image and runtime settings. `containerPort` documents the port the process opens and provides a name that the Service can use as its `targetPort`. A Service's `port` is the port clients dial. The Route selects the frontend Service port named `http`. Environment variables reference names and keys in the ConfigMap and Secret. `volumes` declares the sources and `volumeMounts` places them at paths in the container. CPU and memory requests affect scheduling and quota. Limits cap CPU use and memory allocation.

The frontend and API use `RollingUpdate`, which makes a new Pod ready before removing the old Pod when capacity permits. MySQL uses `Recreate`, which stops the old Pod before the new one mounts the claim. Losing a MySQL Pod can temporarily make API readiness fail. The API liveness probe checks the listener so a database interruption does not trigger an API restart.

## Bonus 1 — Source-to-Image

The frontend BuildConfig uses `strategy.type: Source` and the Sandbox's `openshift/nodejs:22-ubi9` ImageStreamTag. S2I runs `frontend/.s2i/bin/assemble` to install the locked dependencies with `npm ci` and compile Vite. `run` starts the Node server on port 8080. The server serves the Vite output and SPA fallback, preserves the same-origin API proxy and cookie, and provides `/healthz`. The backend BuildConfig also uses `strategy.type: Source`, with Red Hat's `registry.access.redhat.com/ubi9/go-toolset:1.27` builder image, because the Sandbox's `openshift/golang` ImageStream stops at Go 1.18 and `go.mod` needs Go 1.27. S2I runs `backend/.s2i/bin/assemble` to compile the API, install the pinned Goose v3.28.0 binary, and copy the SQL migrations and `start-backend.sh` into `$HOME/app`. It then removes the Go build and module caches. `run` puts those binaries on the `PATH`, points `MIGRATIONS_DIR` at the copied migrations, and starts `start-backend.sh`, which applies Goose migrations before starting the API on port 8082. Both live components are built with S2I. The Phase 2 Containerfiles remain for Podman Compose. [Red Hat build strategies](https://docs.redhat.com/en/documentation/openshift_container_platform/4.22/html/builds_using_buildconfig/build-strategies)

```bash
oc get buildconfigs
oc describe buildconfig backend
oc describe buildconfig frontend-s2i
oc get bc -o custom-columns=NAME:.metadata.name,STRATEGY:.spec.strategy.type
oc start-build backend --commit="$(git rev-parse HEAD)" --follow
oc start-build frontend-s2i --commit="$(git rev-parse HEAD)" --follow
oc get builds
# After deploying with the script, manual steps, or Pipeline, compare these digests.
oc get build FRONTEND_BUILD_NAME -o jsonpath='{.status.output.to.imageDigest}{"\n"}'
oc get deployment frontend -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
oc get pods -l app=frontend -o jsonpath='{.items[0].status.containerStatuses[0].imageID}{"\n"}'
```

## Bonus 2 — OpenShift Pipelines

Install the namespaced ServiceAccount, Role, RoleBinding, Task, and Pipeline after the initial deployment. Tekton starts the backend S2I build and then the frontend S2I build. Each Task waits for its own build to finish and returns that Build's image digest. The deployment Task updates both Deployments to those exact image references, waits for their rollouts, checks the current images, and requests both health endpoints through the HTTPS Route. A failed build, rollout, or health check fails the PipelineRun. The build exit message includes its Build name for logs. [Red Hat OpenShift Pipelines](https://docs.redhat.com/en/documentation/red_hat_openshift_pipelines/1.22/html/about_openshift_pipelines/understanding-openshift-pipelines)

```bash
oc apply -f openshift/pipeline-rbac.yaml -f openshift/pipeline.yaml
# HEAD must already be on GitHub with the Phase 3 files.
revision=$(git rev-parse HEAD)
run=$(sed "s/GIT_COMMIT/$revision/" openshift/pipelinerun.yaml | oc create -f - -o name)
oc get pipelines,pipelineruns,taskruns
oc wait --for=condition=Succeeded "$run" --timeout=30m
oc describe "$run"
```

Before publishing the commit, use the same Pipeline with a temporary ConfigMap workspace containing the local source archive. It is about 100 KiB for this project. This runs both BuildConfigs with binary input. Keep the ConfigMap until the run finishes, then remove it.

```bash
work_dir=$(mktemp -d)
bash openshift/source-archive.sh "$work_dir/source.tar.gz"
oc create configmap tools-pipeline-source --from-file="$work_dir/source.tar.gz"
rm "$work_dir/source.tar.gz"
rmdir "$work_dir"
run=$(sed 's/GIT_COMMIT/local/' openshift/pipelinerun.yaml | {
  cat
  printf '  workspaces:\n    - name: local-source\n      configMap:\n        name: tools-pipeline-source\n'
} | oc create -f - -o name)
oc wait --for=condition=Succeeded "$run" --timeout=30m
oc describe "$run"
oc delete configmap tools-pipeline-source
```

## Troubleshoot

| Symptom | What to check |
| --- | --- |
| Pod `Pending` | `oc describe pod POD`, `oc get pvc,resourcequota`, and `oc get events --sort-by=.metadata.creationTimestamp`. Look for storage binding or quota messages. |
| `ImagePullBackOff` | Check `oc describe pod POD` and `oc get builds,is`. Build and push the tag or digest before applying a Deployment that references it. |
| `CrashLoopBackOff` or failed startup probe | Inspect `oc logs POD --previous`, `oc logs deployment/backend`, and `oc logs deployment/mysql`. Look for Goose errors, missing Secret keys, or MySQL startup and volume errors. |
| Service connection fails | Run `oc get svc,endpointslices` and compare `oc get pods --show-labels` with the Service selector. |
| Route gives 503 | Run `oc describe route frontend` and `oc get endpointslices -l kubernetes.io/service-name=frontend`. Check admission, port name, and ready frontend endpoints. |
| Route opens but sign-in or writes fail | Check `/health` through the Route, backend logs, the `FRONTEND_ORIGINS` ConfigMap key, and browser cookie/domain attributes. Check that the frontend uses relative API URLs. |
| Build or PipelineRun fails | Run `oc logs build/BUILD`, `oc describe pipelinerun RUN`, and `oc get taskruns,pods`. Use `oc logs pod/TASKRUN_POD --all-containers` to see step output. |
| Wrong image tag or S2I runtime | Check the Build digest, the Deployment image, and the running Pod image ID. |

## Cleanup

After any PipelineRuns finish, remove the workloads and public entry point with:

```bash
oc delete -f openshift/route.yaml -f openshift/frontend.yaml -f openshift/backend.yaml
oc delete deployment/mysql service/mysql
```

The PVC and Secret are retained by these commands. If retiring the build workflow, remove the project-specific Pipeline and Task and their RBAC, then remove build resources with `oc delete -f openshift/pipeline.yaml -f openshift/pipeline-rbac.yaml -f openshift/s2i.yaml -f openshift/builds.yaml`. You can also delete the app ConfigMap by name. Deleting `pvc/mysql-data` can permanently destroy the database. To keep its data, retain both `pvc/mysql-data` and `secret/tools-secrets`. Avoid deleting all of `mysql.yaml` for workload-only cleanup, as that file also defines the claim.

## Evaluation practice

| Question | Model answer |
| --- | --- |
| 1. What is Kubernetes? | It schedules and manages containerized applications across nodes. Controllers keep the actual state aligned with the desired state. |
| 2. What is OpenShift? | Red Hat's Kubernetes platform. It adds project management, security controls, Routes, and integrated build tools. |
| 3. What is a Pod? | Kubernetes' smallest deployable unit, containing one or more containers that share a network identity. |
| 4. What is a Deployment? | A controller that manages ReplicaSets and owns the desired version and number of application Pods. |
| 5. What is a ReplicaSet? | A controller that maintains the desired number of Pods for one template. |
| 6. Why use a Deployment instead of a standalone Pod? | It replaces failed Pods and lets us roll out image changes and scale replicas. |
| 7. What is a Service? | A stable network destination for a set of Pods. |
| 8. What is a ClusterIP Service? | A Service reachable on a virtual IP and DNS name within the cluster. |
| 9. How do Services select Pods? | Their selectors match Pod labels. For example, the backend Service selects `app: backend`. |
| 10. What are port and targetPort? | `port` is the port clients use on the Service. `targetPort` is the port on the destination Pod. |
| 11. What is a Route? | An OpenShift resource that maps an external hostname to a Service and can terminate TLS. |
| 12. Why expose only the frontend? | The browser reaches the UI and API through one origin. The backend and database can stay on private Services. |
| 13. How does the frontend reach the backend? | Its reverse proxy sends `/api/` requests to the `backend:8082` Service. |
| 14. How does the backend reach MySQL? | The API and Goose connect to `mysql:3306` with the configured schema and credentials. |
| 15. What is a ConfigMap? | A resource for non-sensitive settings such as the database DNS name and the allowed frontend origin. |
| 16. What is a Secret? | A Kubernetes object for credentials, delivered to containers as env values or mounted files. |
| 17. What is a PVC? | A claim for persistent storage with a requested size and access mode. |
| 18. Why does MySQL need persistent storage? | New Pods can mount the same claim and recover existing tables, users, and shipments. |
| 19. What is RollingUpdate? | Replaces old Pods gradually while ready replacements take over their traffic. |
| 20. What is Recreate? | Stops old Pods before creating new ones. Here it avoids two MySQL Pods using the same disk. |
| 21. Declarative versus imperative? | Declarative YAML describes the intended state. An imperative command tells the server to take an action now. |
| 22. What does oc expose deployment do? | Creates a Service selecting the Deployment's Pods. |
| 23. What does oc expose service do? | Creates a Route targeting the Service. |
| 24. What is Source-to-Image? | OpenShift takes application source and a builder image, runs assembly, and produces a runnable image. |
| 25. What is a BuildConfig? | A reusable recipe defining how OpenShift builds an image and where it pushes the result. |
| 26. What is an ImageStream? | An OpenShift resource tracking available image versions and their digests under named tags. |
| 27. What is an OpenShift Pipeline? | A Tekton workflow that orders Tasks for building, deploying, and verifying software. |
| 28. What is a PipelineRun? | One execution of a Pipeline with inputs, status, and associated TaskRuns. |
| 29. How do we deploy newly built images? | The two build Tasks return digests from their Build objects. The deployment Task sets each Deployment's image to the matching digest and waits for the rollout. |
| 30. How do we troubleshoot a Pod? | Start with `oc describe pod POD` for events and `oc logs POD` for application output. Use `--previous` after a container restart. |

## Record the demo in 2 minutes 50 seconds

| Time | Show |
| --- | --- |
| 0:00–0:20 | In the OpenShift console, select your project and open **Workloads → Deployments**. Show one ready replica for `frontend`, `backend`, and `mysql`. |
| 0:20–0:38 | Open **Networking → Routes** and follow `frontend` to the HTTPS site. In the terminal run `oc get svc,pvc,route` and point to the two private Services and bound claim. |
| 0:38–1:26 | Sign in with a prepared test customer. Create a shipment, reload, then open the saved shipment. The write and read traverse the frontend, API, and database. Keep passwords off screen. |
| 1:26–1:54 | Run `oc get bc -o custom-columns=NAME:.metadata.name,STRATEGY:.spec.strategy.type` to show both `Source` BuildConfigs, then `oc get builds`. Show the completed frontend build and compare its digest to `oc get deployment frontend -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'`. |
| 1:54–2:23 | Open **Pipelines → Pipelines → tools-deploy → PipelineRuns**, select the succeeded run, and show its three completed tasks. Terminal alternative is `oc get pipelineruns,taskruns`. |
| 2:23–2:50 | Show the GitHub `openshift/` directory and README. State that `oc apply` uses the versioned YAML and that the public URL comes from the Route. |

Upload the recording to Google Drive with sharing enabled for the evaluator. Submit its link, the Route URL, and the GitHub repository link using the form in the assignment screenshot.
