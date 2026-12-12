resource "helm_release" "envoy_gateway" {
  name             = "eg"
  repository       = "oci://docker.io/envoyproxy"
  chart            = "gateway-helm"
  namespace        = "envoy-gateway-system"
  create_namespace = true

  # depends_on = [
  #   module.cluster1.eks_managed_node_groups
  # ]
}

resource "helm_release" "strimzi" {
  name             = "my-strimzi-cluster-operator"
  repository       = "oci://quay.io/strimzi-helm"
  chart            = "strimzi-kafka-operator"
  namespace        = "kafka-system"
  create_namespace = true

  # depends_on = [
  #   module.cluster1.eks_managed_node_groups
  # ]
}

# replaced by cassandra-room (k8s/bootstrap/cassandra-room-cluster.yaml). its operator has no public chart, so it's
# installed from the chart in the cassandra-room repository with helm, not here (see k8s/bootstrap/bootstrap.sh)
# resource "helm_release" "k8ssandra" {
#   name             = "k8ssandra"
#   repository       = "https://helm.k8ssandra.io/stable"
#   chart            = "k8ssandra-operator"
#   namespace        = "k8ssandra"
#   create_namespace = true
#
#
#   depends_on = [helm_release.cert_manager]
#
#   # set {
#   #   name  = "cassandra.version"
#   #   value = "4.0.0"
#   # }
# }

resource "helm_release" "flink_operator" {
  name             = "flink-operator"
  repository       = "https://downloads.apache.org/flink/flink-kubernetes-operator-1.15.0/"
  chart            = "flink-kubernetes-operator"
  namespace        = "flink"
  create_namespace = true

  depends_on = [helm_release.cert_manager]

  set {
    name  = "webhook.create"
    value = "true"
  }

  # without these the default max heap is a quarter of the node, about 7 GiB, and the jvm has no reason to give it back
  set {
    name  = "jvmArgs.operator"
    value = "-Xms64m -Xmx256m"
  }
  set {
    name  = "jvmArgs.webhook"
    value = "-Xms64m -Xmx128m"
  }
  set {
    name  = "operatorPod.resources.requests.memory"
    value = "384Mi"
  }
  set {
    name  = "operatorPod.resources.limits.memory"
    value = "640Mi"
  }
  set {
    name  = "operatorPod.webhook.resources.requests.memory"
    value = "256Mi"
  }
  set {
    name  = "operatorPod.webhook.resources.limits.memory"
    value = "384Mi"
  }
}

resource "helm_release" "trust_manager" {
  name       = "trust-manager"
  repository = "https://charts.jetstack.io"
  chart      = "trust-manager"
  namespace  = "cert-manager"

  set {
    name  = "app.trust.namespace"
    value = "cert-manager"
  }
}

resource "helm_release" "cert_manager" {
  name             = "cert-manager"
  repository       = "https://charts.jetstack.io"
  chart            = "cert-manager"
  namespace        = "cert-manager"
  create_namespace = true

  set {
    name  = "installCRDs"
    value = "true"
  }

  set {
    name  = "config.apiVersion"
    value = "controller.config.cert-manager.io/v1alpha1"
  }

  set {
    name  = "config.kind"
    value = "ControllerConfiguration"
  }

  set {
    name  = "config.enableGatewayAPI"
    value = "true"
  }

  # values = [
  #   yamlencode({
  #     nodeSelector = {
  #       "node.kubernetes.io/instance-type" = local.idle_node
  #     }
  #     webhook = {
  #       nodeSelector = {
  #         "node.kubernetes.io/instance-type" = local.idle_node
  #       }
  #     }
  #     cainjector = {
  #       nodeSelector = {
  #         "node.kubernetes.io/instance-type" = local.idle_node
  #       }
  #     }
  #   })
  # ]

  # depends_on = [
  #   module.cluster1.eks_managed_node_groups
  # ]
}

variable "argocd_github_webhook_secret" {
  description = "Secret of the github webhook, argo cd rejects webhook calls not signed with it"
  type        = string
  sensitive   = true
}

resource "helm_release" "argocd" {
  name       = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  # pinned, so terraform apply never upgrades argo cd by surprise (chart 10.9.6 = argo cd v3.5.3)
  version          = "10.9.6"
  namespace        = "argocd"
  create_namespace = true

  values = [
    yamlencode({
      server = {
        # plain http, public tls ends at the envoy gateway; the ui is only reached through kubectl port-forward,
        # the gateway exposes nothing but POST /api/webhook (k8s/bootstrap/argocd-webhook.yaml)
        extraArgs = ["--insecure"]
        service = {
          type = "ClusterIP"
        }
        replicas    = 1
        autoscaling = { enabled = false }
      }
      repoServer = {
        replicas    = 1
        autoscaling = { enabled = false }
      }
      controller = {
        replicas = 1
      }
      applicationSet = {
        replicaCount = 1
      }
      redis-ha = {
        enabled = false
      }
      notifications = {
        enabled = false
      }
      # no sso, login is the admin account
      dex = {
        enabled = false
      }
      configs = {
        cm = {
          # resource types the holiday app never deploys, the controller stops caching and watching them.
          # appended to the chart's default exclusions. Remove a group here before the chart starts using it
          resourceExclusionsAdditional = [
            # kafka (strimzi)
            { apiGroups = ["kafka.strimzi.io", "core.strimzi.io"], kinds = ["*"] },
            # vitess
            { apiGroups = ["planetscale.com"], kinds = ["*"] },
            # postgres (cloudnativepg)
            { apiGroups = ["postgresql.cnpg.io"], kinds = ["*"] },
            # cassandra (cassandra-room)
            { apiGroups = ["cassandraroom.pbonard.github.io"], kinds = ["*"] },
            # certificates
            { apiGroups = ["cert-manager.io", "acme.cert-manager.io", "trust.cert-manager.io"], kinds = ["*"] },
            # valkey, grafana alloy, k3s internals, experimental gateway api
            # (sealed secrets stay watched, so they can be managed by argo cd later)
            {
              apiGroups = [
                "valkey.io", "monitoring.grafana.com", "helm.cattle.io", "k3s.cattle.io",
                "gateway.networking.x-k8s.io",
              ]
              kinds = ["*"]
            },
            # the noisiest type, health never reads it
            { apiGroups = ["", "events.k8s.io"], kinds = ["Event"] },
          ]
        }
      }
    })
  ]

  # kept out of the values and the repo, set with TF_VAR_argocd_github_webhook_secret
  set_sensitive {
    name  = "configs.secret.githubSecret"
    value = var.argocd_github_webhook_secret
  }
}

# flux keeps the cluster at what howwasread's infra/k8s/helm on main says, see forfutureusage/flux.yaml.
# install by hand with -target; only the controllers this setup uses, ci writes the image tags itself
# resource "helm_release" "flux" {
#   name       = "flux"
#   repository = "https://fluxcd-community.github.io/helm-charts"
#   chart      = "flux2"
#   # pinned, so terraform apply never upgrades flux by surprise (chart 2.19.1 = flux 2.9.5)
#   version          = "2.19.1"
#   namespace        = "flux-system"
#   create_namespace = true
#
#   values = [
#     yamlencode({
#       # fetches the repo
#       sourceController = { create = true }
#       # applies flux.yaml's objects when they live in git, kept for later
#       kustomizeController = { create = true }
#       # runs helm upgrade for the HelmRelease
#       helmController = { create = true }
#       # receives the github webhook
#       notificationController = { create = true }
#       # image tag automation, ci already writes the tags
#       imageAutomationController = { create = false }
#       imageReflectionController = { create = false }
#     })
#   ]
# }

resource "helm_release" "sealed_secrets" {
  name       = "sealed-secrets-controller"
  repository = "oci://registry-1.docker.io/bitnamicharts"
  chart      = "sealed-secrets"
  namespace  = "kube-system"

  # values = [
  #   yamlencode({
  #     nodeSelector = {
  #       "node.kubernetes.io/instance-type" = local.idle_node
  #     }
  #   })
  # ]

  # depends_on = [
  #   module.cluster1.eks_managed_node_groups
  # ]
}

resource "helm_release" "reflector" {
  name       = "reflector-controller"
  repository = "oci://ghcr.io/emberstack/helm-charts"
  chart      = "reflector"
  namespace  = "kube-system"

  # values = [
  #   yamlencode({
  #     nodeSelector = {
  #       "node.kubernetes.io/instance-type" = local.idle_node
  #     }
  #   })
  # ]

  # depends_on = [
  #   module.cluster1.eks_managed_node_groups
  # ]
}

resource "helm_release" "alloy" {
  name             = "alloy"
  repository       = "https://grafana.github.io/helm-charts"
  chart            = "alloy"
  namespace        = "monitoring"
  create_namespace = true

  # Passing the complete Alloy River configuration via YAML values
  values = [
    <<-EOF
    alloy:
      envFrom:
        - secretRef:
            name: grafanacloud

      configMap:
        create: true
        content: |
          // 2. Read the environment variable in the Loki config
          loki.write "grafanacloud" {
            endpoint {
              url = "https://logs-prod-030.grafana.net/loki/api/v1/push"

              basic_auth {
                username = "1654261"
                password = sys.env("GRAFANA_CLOUD_TOKEN")
              }
            }
          }

          // ==========================================
          // 2. KUBERNETES DISCOVERY & BASE LABELS
          // ==========================================
          discovery.kubernetes "pods" {
            role = "pod"
          }

          discovery.relabel "base_labels" {
            targets = discovery.kubernetes.pods.targets

            rule {
              source_labels = ["__meta_kubernetes_namespace"]
              target_label  = "namespace"
            }
            rule {
              source_labels = ["__meta_kubernetes_pod_name"]
              target_label  = "pod"
            }
            rule {
              source_labels = ["__meta_kubernetes_pod_container_name"]
              target_label  = "container"
            }
          }

          // ==========================================
          // 3. Default
          // ==========================================
          discovery.relabel "none" {
            targets = discovery.relabel.base_labels.output
            rule {
              action        = "keep"
              // Targets the new label we added to your Helm template
              source_labels = ["__meta_kubernetes_pod_label_framework"]
              regex         = "none"
            }
          }

          loki.source.kubernetes "default_logs" {
            targets    = discovery.relabel.none.output
            forward_to = [loki.write.grafanacloud.receiver]
          }

          // ==========================================
          // 4. SPRING BOOT APPLICATIONS
          // ==========================================
          discovery.relabel "spring_apps" {
            targets = discovery.relabel.base_labels.output
            rule {
              action        = "keep"
              source_labels = ["__meta_kubernetes_pod_label_framework"]
              regex         = "spring-boot"
            }
          }

          loki.source.kubernetes "spring_logs" {
            targets    = discovery.relabel.spring_apps.output
            // Route to the multiline processor first
            forward_to = [loki.process.spring_multiline.receiver]
          }

          loki.process "spring_multiline" {
            // Forward processed logs to Loki
            forward_to = [loki.write.grafanacloud.receiver]

            stage.multiline {
              // Matches standard Spring Boot timestamp format: YYYY-MM-DD HH:MM:SS.mmm
              firstline     = "^\\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2}:\\d{2}\\.\\d{3}"
              max_wait_time = "3s"
            }
          }
    EOF
  ]
}

resource "helm_release" "valkey_operator" {
  name             = "valkey-operator"
  repository       = "https://valkey.io/valkey-helm"
  chart            = "valkey-operator"
  namespace        = "valkey-system"
  create_namespace = true

  # values = [
  #   yamlencode({
  #     nodeSelector = {
  #       "node.kubernetes.io/instance-type" = local.idle_node
  #     }
  #   })
  # ]

  # depends_on = [
  #   module.cluster0.eks_managed_node_groups
  # ]
}

resource "helm_release" "garage_operator" {
  name       = "garage-operator"
  repository = "oci://ghcr.io/rajsinghtech/charts"
  chart      = "garage-operator"
  # pinned, so terraform apply never upgrades the operator by surprise
  version          = "0.8.2"
  namespace        = "garage"
  create_namespace = true

  # admission and conversion webhooks get their certificates from cert-manager
  depends_on = [helm_release.cert_manager]
}

resource "helm_release" "opensearch_operator" {
  name       = "opensearch-operator"
  repository = "https://opensearch-project.github.io/opensearch-k8s-operator/"
  chart      = "opensearch-operator"
  # pinned, so terraform apply never upgrades the operator by surprise (chart 3.0.14 = operator 3.0.0)
  version          = "3.0.14"
  namespace        = "opensearch"
  create_namespace = true

  values = [
    yamlencode({
      # a fresh install, the deprecated opensearch.opster.io/v1 crds and webhooks are never needed
      legacyAPI = { enabled = false }
    })
  ]

  # validation webhooks get their certificates from cert-manager
  depends_on = [helm_release.cert_manager]
}

# the cloudnativepg operator (github.com/cloudnative-pg/cloudnative-pg). The clusters are in k8s/bootstrap
# (airflow-postgres.yaml). it makes its own webhook certificates, so it needs no cert-manager. it watches every namespace
resource "helm_release" "cnpg_operator" {
  name       = "cnpg"
  repository = "https://cloudnative-pg.github.io/charts"
  chart      = "cloudnative-pg"
  # pinned, so terraform apply never upgrades the operator by surprise (chart 0.29.2 = operator 1.30.2)
  version = "0.29.2"
  # the operator and the clusters it runs, airflow-postgres (k8s/bootstrap/airflow-postgres.yaml). moved from
  # cnpg-system: its crds keep (helm.sh/resource-policy), a reinstall takes them over once their
  # meta.helm.sh/release-namespace says cnpg
  namespace        = "cnpg"
  create_namespace = true

  values = [
    yamlencode({
      resources = {
        requests = { cpu = "50m", memory = "100Mi" }
        limits   = { memory = "256Mi" }
      }
    })
  ]
}

# airflow (the official chart), for the daily jobs of holidayfriend-server's airflow/. LocalExecutor: the tasks run in the
# scheduler's pod, and a task that needs more starts its own pod. Before installing it:
#   k8s/sealedsecret/sealed-secret-airflow.yaml   the database password, the connection, fernet, jwt and api keys
#   k8s/bootstrap/airflow-postgres.yaml           the metadata database in cnpg
#   holidayfriend-server: kubectl apply -k airflow/   the dags folder's config map and the role its pods run with
# the airflow namespace is this release's: on a first install the sealed secret's airflow-secrets and the dags' config
# map can't be applied before it, so apply them once terraform has made it. the pods wait for them, within timeout
# the ui, no login: kubectl port-forward -n airflow svc/airflow-api-server 8080, nothing outside reaches it
resource "helm_release" "airflow" {
  name       = "airflow"
  repository = "https://airflow.apache.org"
  chart      = "airflow"
  # pinned, so terraform apply never upgrades airflow by surprise (chart 1.22.0 = airflow 3.2.2)
  version   = "1.22.0"
  namespace = "airflow"
  create_namespace = true
  # the first install migrates the database before the pods are ready
  timeout = 900

  values = [
    yamlencode({
      executor = "LocalExecutor"
      # the dags' pods are in their own namespaces, each with its role (holidayfriend-server airflow/rbac.yaml)
      allowPodLaunching = false

      # the database is cnpg's airflow-postgres (airflow-secrets' connection), the rest is for other executors or not
      # needed
      postgresql = { enabled = false }
      pgbouncer  = { enabled = false }
      redis      = { enabled = false }
      statsd     = { enabled = false }
      # no deferrable tasks
      triggerer = { enabled = false }

      # one secret for the four, sealed: the chart would make new jwt and api keys at each upgrade
      data                   = { metadataSecretName = "airflow-secrets" }
      fernetKeySecretName    = "airflow-secrets"
      jwtSecretName          = "airflow-secrets"
      apiSecretKeySecretName = "airflow-secrets"

      # with terraform's wait, a hook job would only run after the pods that wait for it are ready
      migrateDatabaseJob = {
        useHelmHooks = false
        resources = {
          requests = { cpu = "100m", memory = "256Mi" }
          limits   = { memory = "512Mi" }
        }
      }
      # the default user is admin/admin, the simple auth manager below has no users
      createUserJob = { enabled = false }

      config = {
        core = {
          # everyone who reaches the ui is admin: only a port-forward does
          auth_manager                   = "airflow.api_fastapi.auth.managers.simple.simple_auth_manager.SimpleAuthManager"
          simple_auth_manager_all_admins = "True"
          # tasks at once in the scheduler's pod
          parallelism = 4
        }
        api = {
          # the chart's default is 4 processes of the whole api
          workers = 1
        }
        dag_processor = {
          # a changed config map shows within a minute or two
          refresh_interval = 60
        }
      }

      # the dags folder is holidayfriend-server's airflow-dags config map
      volumes      = [{ name = "dags", configMap = { name = "airflow-dags" } }]
      volumeMounts = [{ name = "dags", mountPath = "/opt/airflow/dags", readOnly = true }]

      scheduler = {
        resources = {
          requests = { cpu = "200m", memory = "512Mi" }
          limits   = { memory = "1Gi" }
        }
        logGroomerSidecar = {
          resources = {
            requests = { cpu = "10m", memory = "32Mi" }
            limits   = { memory = "128Mi" }
          }
        }
      }
      apiServer = {
        resources = {
          requests = { cpu = "100m", memory = "384Mi" }
          limits   = { memory = "768Mi" }
        }
      }
      dagProcessor = {
        resources = {
          requests = { cpu = "100m", memory = "256Mi" }
          limits   = { memory = "512Mi" }
        }
        logGroomerSidecar = {
          resources = {
            requests = { cpu = "10m", memory = "32Mi" }
            limits   = { memory = "128Mi" }
          }
        }
      }
    })
  ]

  depends_on = [helm_release.cnpg_operator]
}

# the milvus operator (github.com/zilliztech/milvus-operator). The cluster is in k8s/bootstrap (milvus.yaml). its
# webhook is off by default, so it needs no cert-manager
resource "helm_release" "milvus_operator" {
  name       = "milvus-operator"
  repository = "https://zilliztech.github.io/milvus-operator/"
  chart      = "milvus-operator"
  # pinned, so terraform apply never upgrades the operator by surprise
  version          = "1.3.13"
  namespace        = "milvus-operator"
  create_namespace = true

  values = [
    yamlencode({
      resources = {
        requests = { cpu = "50m", memory = "100Mi" }
        limits   = { memory = "512Mi" }
      }
    })
  ]
}

# resource "helm_release" "metrics_server" {
#   name       = "metrics-server"
#   repository = "https://kubernetes-sigs.github.io/metrics-server/"
#   chart      = "metrics-server"
#   namespace  = "kube-system"
#
#   depends_on = [
#     module.cluster1.eks_managed_node_groups
#   ]
# }
