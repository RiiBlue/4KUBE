# Fleetman sur Kubernetes – projet 4KUBE

Dépôt distant : https://github.com/RiiBlue/4KUBE (privé, accès en lecture donné à l'enseignant)
Équipe : Evan Gesret, Antoine Julien, Martin Crocquevieille, Andrea Coustenoble 

## 1. Architecture

L'application Fleetman suit en temps réel des véhicules sur une carte. Elle est déployée en **GitOps** sur un cluster kind : le dépôt Git est la seule source de vérité, et Argo CD applique au cluster tout ce qui est poussé sur `main`.

```
                       Navigateur : http://localhost:30080
                                     │
┌──────────────────────────── cluster kind "fleetman" ────────────────────────────┐
│ control-plane (port 30080)      worker          worker2         worker3          │
│                                                                                  │
│ envoy-gateway-system : Service NodePort 30080 ──► Pods Envoy (Gateway)           │
│                                                        │ HTTPRoute               │
│ fleetman (Pod Security Standard restricted + NetworkPolicies) :                  │
│    web-app (x2) ──/api/──► api-gateway (x2) ──► position-tracker (x2)            │
│                                                   │            │                 │
│    position-simulator (x1) ──► queue (x1) ◄───────┘            ▼                 │
│                                                         mongodb (x1, volume)     │
│ argocd : Argo CD (déploie tout depuis GitHub)                                    │
│ kube-system : contrôleur Sealed Secrets (déchiffre le Secret MongoDB)            │
└──────────────────────────────────────────────────────────────────────────────────┘
```

| Composant | Rôle | Réplicas |
|---|---|---|
| `fleetman-position-simulator` | génère des positions de véhicules et les envoie à la queue | 1 |
| `fleetman-queue` | ActiveMQ : transmet les positions du simulator au tracker | 1 |
| `fleetman-position-tracker` | lit la queue, stocke les positions dans MongoDB, les sert par une API REST | 2 |
| `fleetman-mongodb` | base de données, sur un volume persistant | 1 |
| `fleetman-api-gateway` | API appelée par la web-app, relaie vers le tracker | 2 |
| `fleetman-web-app` | site web (nginx), seul composant joint par la Gateway | 2 |

Le cluster compte **1 control-plane et 3 workers** : le control-plane ne fait tourner aucune application (taint), et avec 3 workers les réplicas restent répartis sur deux nœuds même quand un worker tombe (section 7).

## 2. Organisation du dépôt et des charts

```
├── README.md
├── docs/                         # captures et journaux des tests (preuves, section 8)
├── bootstrap/                    # les seules étapes manuelles (section 4)
│   ├── kind-config.yaml          # cluster : 1 control-plane + 3 workers
│   ├── argocd-values.yaml        # values du chart Argo CD
│   ├── root-app.yaml             # app of apps : l'unique kubectl apply
│   └── sealed-secrets-cert.pem   # certificat public Sealed Secrets (sert à chiffrer)
├── argocd/apps/                  # Applications Argo CD créées par la root app
├── charts/
│   ├── fleetman-lib/             # library chart commune
│   └── fleetman-*/               # un chart par composant (6)
├── platform/                     # hors charts : namespace, NetworkPolicies, Gateway, Secret chiffré
└── scripts/lint-charts.ps1 / .sh # helm lint de tous les charts
```

- `charts/` contient ce qui est **paramétrable** : un dossier = un composant = une Application Argo CD, générée automatiquement par l'ApplicationSet.
- `platform/` contient ce qui n'est **pas** un composant, en YAML brut.
- `argocd/` décrit **ce que** Argo CD déploie et **dans quel ordre**.

Chaque chart de composant ne contient que son `values.yaml` et des templates d'une ligne qui appellent la library chart, par exemple `{{ include "fleetman-lib.deployment" . }}` (voir 6.1).

## 3. Prérequis (outils et versions figées)

| Outil | Version |
|---|---|
| Docker Desktop | au moins 8 Go de mémoire |
| kind | v0.33.0 (image de nœud `kindest/node:v1.37.0`, figée par son empreinte) |
| kubectl | v1.36 ou v1.37 |
| Helm | v4.3.2 |
| kubeseal | v0.41.2 (seulement pour chiffrer un nouveau mot de passe) |

| Composant installé | Version figée |
|---|---|
| Argo CD (chart officiel `argo/argo-cd`) | 10.20.0 (Argo CD v3.6.3) |
| Envoy Gateway (chart OCI `docker.io/envoyproxy/gateway-helm`) | 1.10.0 |
| Sealed Secrets (chart `bitnami.github.io/sealed-secrets`) | 2.22.0 (contrôleur 0.41.2) |
| MongoDB | `mongo:8.0.38` |
| Images de l'application | `supinfo4kube/*:1.1.0` (x86-64) |

## 4. Procédure : d'un cluster vide à l'application

Depuis la racine du dépôt :

**1. Le cluster** (1 control-plane + 3 workers, CNI kindnet, port 30080 publié) :

```bash
kind create cluster --config bootstrap/kind-config.yaml
kubectl get nodes
```

**2. Argo CD**, par son chart Helm officiel en version figée :

```bash
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update
helm upgrade --install argocd argo/argo-cd --version 10.20.0 -n argocd --create-namespace -f bootstrap/argocd-values.yaml --wait
```

**3. L'accès d'Argo CD au dépôt privé.** Argo CD télécharge les fichiers du projet **depuis GitHub** (même si vous avez le zip). Le dépôt étant privé, il lui faut un **jeton GitHub** personnel, qui remplace le mot de passe. Il n'est jamais écrit dans le dépôt : chacun utilise le sien.

1. Accepter l'invitation au dépôt `RiiBlue/4KUBE` (e-mail de GitHub, ou https://github.com/RiiBlue/4KUBE/invitations).
2. Créer le jeton : GitHub → photo de profil → **Settings** → **Developer settings** → **Personal access tokens** → **Tokens (classic)** → **Generate new token (classic)**. Cocher la portée **`repo`**, choisir une expiration courte (7 jours suffisent), puis **Generate token** et copier la valeur (`ghp_…`), affichée une seule fois.
   Il faut un jeton **classic** : un jeton *fine-grained* ne peut pas viser un dépôt qui appartient à un autre compte personnel.
3. Le donner à Argo CD, en remplaçant `<login-github>` par votre identifiant GitHub et `<jeton>` par la valeur copiée :

```bash
kubectl create secret generic repo-4kube -n argocd --from-literal=type=git --from-literal=url=https://github.com/RiiBlue/4KUBE.git --from-literal=username=<login-github> --from-literal=password=<jeton>
kubectl label secret repo-4kube -n argocd argocd.argoproj.io/secret-type=repository
```

Le jeton ne sert qu'à lire le dépôt ; il peut être supprimé sur GitHub après la correction.

**4. Le Secret MongoDB.** Le SealedSecret du dépôt ne se déchiffre qu'avec la clé privée de **notre** cluster. Sur un autre cluster, créez le Secret vous-même, **avant** l'étape 5 (mot de passe au choix, gardez les noms `username` et `password`) :

```bash
kubectl create namespace fleetman
kubectl create secret generic fleetman-mongodb-credentials -n fleetman --from-literal=username=fleetman-admin --from-literal=password=<au-choix>
```

**5. L'unique commande** qui déploie tout le reste :

```bash
kubectl apply -f bootstrap/root-app.yaml
kubectl get applications -n argocd -w
```

En 4 à 5 minutes (téléchargement des images compris), les Applications sont déployées :

- sur **notre** cluster : les 10 Applications sont `Synced` / `Healthy` (preuve en section 8) ;
- sur **un autre** cluster : 8 Applications `Healthy`, et `fleetman-platform` puis `root` en `Degraded`. C'est **attendu** : le SealedSecret ne peut pas être déchiffré sans notre clé privée. L'application fonctionne quand même, avec le Secret créé à l'étape 4.

**6. Accès** :

- application : **http://localhost:30080** ;
- interface Argo CD :

```bash
kubectl get secret argocd-initial-admin-secret -n argocd -o jsonpath="{.data.password}" | base64 --decode; echo
kubectl port-forward svc/argocd-server -n argocd 8443:443
```

La première commande affiche le mot de passe initial du compte `admin`. Ouvrir ensuite https://localhost:8443 (accepter l'avertissement du certificat autosigné) et se connecter en `admin`.

**Remarque d'exploitation** : le tracker relit toutes les positions d'un véhicule à chaque appel. Après plusieurs jours, la collection compte plus de 100 000 positions et l'API ralentit. Un index MongoDB, créé une fois sur les données, divise le temps de réponse par dix (de 10 s à moins d'1 s sur notre cluster) :

```bash
kubectl exec -n fleetman deploy/fleetman-mongodb -- bash -c 'mongosh -u "$MONGO_INITDB_ROOT_USERNAME" -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin --quiet --eval "db.getSiblingDB(\"test\").vehiclePosition.createIndex({name: 1, timestamp: -1})"'
```

La sonde de disponibilité du tracker laisse 5 s à l'API pour répondre, pour la même raison.

## 5. Modifier l'application (ex. changer une image)

Tout passe par Git : Argo CD surveille la branche `main` et applique chaque nouveau commit (il vérifie toutes les 30 s, `timeout.reconciliation`). Inutile de modifier le cluster à la main avec `kubectl` : le self-heal annule la modification.

Exemple : on passe le position-tracker à une nouvelle version d'image.

1. On récupère la dernière version du dépôt : `git pull`.
2. Dans `charts/fleetman-position-tracker/values.yaml`, on change le tag, toujours une version figée et jamais `latest` :
   ```yaml
   image:
     repository: supinfo4kube/position-tracker
     tag: "1.1.0"   # remplacer par la nouvelle version
   ```
   On procède de la même façon pour le nombre de réplicas (`replicaCount`) ou une variable d'environnement (`env`).
3. On vérifie les charts : `.\scripts\lint-charts.ps1` sous Windows, `./scripts/lint-charts.sh` sous macOS/Linux.
4. On commite et on pousse :
   ```bash
   git commit -am "feat(tracker): passe le position-tracker en version x.y.z"
   git push
   ```
5. Argo CD déploie le changement en 30 s au plus, ou tout de suite avec *Refresh* dans l'interface. Le Deployment remplace les Pods un par un (rolling update) : l'ancien Pod n'est arrêté qu'une fois le nouveau prêt, donc le service ne s'interrompt pas.
6. On vérifie le résultat :
   ```bash
   kubectl get application fleetman-position-tracker -n argocd
   kubectl get pods -n fleetman -l app.kubernetes.io/name=fleetman-position-tracker
   ```

**Retour arrière** : `git revert <commit>` puis `git push` ; Argo CD redéploie la version précédente.

## 6. Choix techniques
### 6.1 Library chart et charts

Les 6 composants ont besoin des mêmes objets : Deployment, Service, PodDisruptionBudget, volume, labels et sécurité. Au lieu de les écrire 6 fois, ils sont écrits **une seule fois** dans la library chart `charts/fleetman-lib` (`type: library`). Elle ne s'installe pas seule : chaque chart de composant la déclare en dépendance (`repository: file://../fleetman-lib`) et appelle ses modèles avec `include`.

| Fichier | Rôle |
|---|---|
| `_helpers.tpl` | labels standards `app.kubernetes.io/name`, `instance`, `version`, `managed-by` ; les labels de sélection (`name`, `instance`) ne changent jamais, car le `selector` d'un Deployment est immuable |
| `_security.tpl` | securityContext commun (voir 6.4) ; seul l'UID est paramétrable, la sécurité ne peut pas être désactivée par un chart |
| `_env.tpl` | variables d'environnement : valeurs simples (`env`) ou lues dans un Secret (`envFromSecret`) |
| `_deployment.tpl` | Deployment ; tolérances de 30 s si un nœud tombe ; dès 2 réplicas, répartition sur des nœuds différents (`topologySpreadConstraints`) ; dossiers inscriptibles (`writableDirs`) en `emptyDir` ; volume persistant si besoin |
| `_service.tpl` | Service `ClusterIP`, seulement si le composant est appelé par un autre |
| `_pdb.tpl` | PodDisruptionBudget `minAvailable: 1`, automatique dès 2 réplicas |
| `_pvc.tpl` | PersistentVolumeClaim `ReadWriteOnce` (MongoDB) |

Ce qui varie d'un composant à l'autre est dans son `values.yaml` : image et tag figé, nombre de réplicas, ressources (requests et limits), ports, sondes, variables d'environnement, UID, dossiers inscriptibles, volume. Tous les charts passent `helm lint` sans erreur (`scripts/lint-charts.ps1`).

### 6.2 Configuration des microservices

**Profil imposé** : le simulator, le tracker et l'api-gateway sont des applications Spring Boot (`supinfo4kube/*:1.1.0`) lancées avec le profil `production-microservice`. Ce profil cherche les autres services dans le namespace `default` (`*.default.svc.cluster.local`), alors que l'application tourne dans `fleetman`. Plutôt que de reconstruire les images, on remplace ces adresses par des **variables d'environnement** : Spring lit `SPRING_DATA_MONGODB_HOST` comme la propriété `spring.data.mongodb.host`.

| Composant | Propriété du profil | Variable qui la remplace |
|---|---|---|
| simulator, tracker | `spring.activemq.broker-url` | `SPRING_ACTIVEMQ_BROKER_URL` |
| tracker | `spring.data.mongodb.host` | `SPRING_DATA_MONGODB_HOST` |
| api-gateway | `position-tracker-url` | `POSITION_TRACKER_URL` |

Les valeurs sont dans le `values.yaml` de chaque chart (`env`), sous la forme `<service>.fleetman.svc.cluster.local`.

Le tracker doit aussi s'authentifier auprès de MongoDB. L'utilisateur et le mot de passe sont lus dans le Secret `fleetman-mongodb-credentials` (`envFromSecret`, voir 6.3), jamais écrits dans les values. On ajoute `SPRING_DATA_MONGODB_AUTHENTICATIONDATABASE=admin`, car MongoDB crée l'utilisateur dans la base `admin`.

**Nombre de réplicas** :

- **position-simulator : 1**. Deux simulateurs enverraient chaque position en double ;
- **position-tracker et api-gateway : 2**. Toutes les requêtes de la web-app passent par eux : si un réplica tombe, l'autre continue de répondre.

Dès qu'un composant a plus d'un réplica, la library chart répartit ses Pods sur des nœuds différents (`topologySpreadConstraints`) et ajoute un PodDisruptionBudget `minAvailable: 1` (voir section 7).

**Sondes** du tracker et de l'api-gateway :

- `startupProbe` (TCP sur le port 8080, toutes les 5 s, 30 essais) : Spring Boot a jusqu'à 150 s pour démarrer avant que les autres sondes prennent le relais ;
- `readinessProbe` (HTTP sur `/vehicles/` pour le tracker, `/` pour l'api-gateway) : le Pod ne reçoit du trafic que si l'API répond vraiment ;
- `livenessProbe` (TCP sur le port 8080) : Kubernetes redémarre le conteneur s'il ne répond plus. On teste le port et pas l'API : si MongoDB tombe, le tracker ne doit pas redémarrer en boucle, il n'y est pour rien.

Le simulator n'a ni Service ni sonde : il n'ouvre aucun port et personne ne l'appelle. Si Java s'arrête, le conteneur s'arrête aussi et Kubernetes le relance (`restartPolicy: Always`).

**Ressources** : les requests (`100m` CPU, `384Mi` de mémoire, `256Mi` pour le simulator) servent au placement des Pods ; les limits (`1` CPU, `512Mi`, `384Mi` pour le simulator) empêchent un service d'accaparer le nœud. La limite CPU est large pour que Java démarre vite.

### 6.3 Stockage et secrets

**MongoDB** (`charts/fleetman-mongodb`) :

- image `mongo:8.0.38` : la 3.6 d'origine n'est plus maintenue ; 8.0.38 est le dernier patch de la branche 8.0, maintenue et compatible avec le tracker ;
- données sur un **PersistentVolumeClaim** `ReadWriteOnce` de 1 Gi (`fleetman-mongodb-data`), monté sur `/data/db`, sur la StorageClass par défaut de kind (`standard`, local-path) : les données survivent au redémarrage ou à la suppression du Pod ;
- `strategy: Recreate` : un volume `ReadWriteOnce` ne peut pas servir à deux Pods ; l'ancien Pod est arrêté avant le démarrage du nouveau ;
- identifiants lus dans le Secret `fleetman-mongodb-credentials` (`MONGO_INITDB_ROOT_USERNAME` / `MONGO_INITDB_ROOT_PASSWORD`), jamais écrits dans les values. MongoDB crée l'utilisateur au premier démarrage sur un volume vide ; le tracker s'authentifie sur la base `admin`.

**Queue** (`charts/fleetman-queue`) : ActiveMQ sans volume persistant (`emptyDir`). Les positions sont éphémères et réémises en continu par le simulator.

**Choix du stockage** : local-path est le stockage disponible sur kind. Il assure la **persistance** (survie aux redémarrages), pas la haute disponibilité : le volume est un dossier sur le disque d'un seul worker (voir section 7). En production, il faudrait un stockage répliqué (Longhorn, Ceph, disque cloud) ou un replica set MongoDB.

**Secret chiffré avec Sealed Secrets** : aucun mot de passe en clair dans Git.

- Le contrôleur Sealed Secrets (chart 2.22.0, `argocd/apps/sealed-secrets.yaml`, vague -3) tourne dans `kube-system` et détient la **clé privée**, qui ne quitte jamais le cluster.
- Le **certificat public** (`bootstrap/sealed-secrets-cert.pem`) sert seulement à chiffrer : il n'a rien de secret.
- Le fichier chiffré `platform/secrets/mongodb-sealedsecret.yaml` (SealedSecret) est dans Git ; Argo CD l'applique (Application `fleetman-platform`) et le contrôleur le transforme en Secret `fleetman-mongodb-credentials`.

Le SealedSecret a été créé hors ligne en une commande ; le mot de passe est saisi au clavier et n'est écrit dans aucun fichier :

```bash
read -rs "pw?Mot de passe MongoDB : "; echo
kubectl create secret generic fleetman-mongodb-credentials -n fleetman \
  --from-literal=username=fleetman-admin --from-literal=password="$pw" \
  --dry-run=client -o yaml \
  | kubeseal --cert bootstrap/sealed-secrets-cert.pem --format yaml \
      --sealed-secret-file platform/secrets/mongodb-sealedsecret.yaml
unset pw
```

**Pour le correcteur** : le SealedSecret ne se déchiffre que sur le cluster du groupe, qui détient la clé privée. Sur un autre cluster, créez vous-même le Secret **avant** la root app (mot de passe au choix) :

```bash
kubectl create namespace fleetman
kubectl create secret generic fleetman-mongodb-credentials -n fleetman \
  --from-literal=username=fleetman-admin --from-literal=password=<au-choix>
```

### 6.4 Sécurité : moindre privilège et Pod Security Standards

**Profil restricted** : le namespace `fleetman` (`platform/namespace/namespace.yaml`) porte les labels Pod Security Admission `enforce`, `audit` et `warn` au niveau `restricted`. Un Pod non conforme est refusé à la création (preuve en section 8).

**securityContext commun**, écrit une seule fois dans la library chart (`_security.tpl`) et appliqué à tous les Pods :

| Paramètre | Effet |
|---|---|
| `runAsNonRoot: true` + `runAsUser` | jamais root ; UID propre à chaque image : **10001** (Java : simulator, tracker, api-gateway, queue), **100** (`nginx`, web-app), **999** (`mongodb`) |
| `allowPrivilegeEscalation: false` | un processus ne peut pas gagner plus de droits que son parent |
| `capabilities.drop: [ALL]` | aucune capacité Linux |
| `readOnlyRootFilesystem: true` | système de fichiers en lecture seule ; seuls les dossiers où l'image écrit sont montés en `emptyDir` (`writableDirs` : `/tmp` partout, `/var/cache/nginx` pour la web-app, `data` et `tmp` d'ActiveMQ pour la queue, `/data/configdb` pour MongoDB) |
| `seccompProfile: RuntimeDefault` | filtre des appels système par défaut du runtime |

**web-app** : nginx écoute sur le port 80, interdit à un utilisateur non-root. Son `nginx.conf` est remplacé par une ConfigMap montée par-dessus (`subPath`) : écoute sur 8080, fichiers temporaires dans `/tmp`, API appelée dans le namespace `fleetman`.

### 6.5 Réseau : NetworkPolicies et Gateway API

**Point d'entrée unique : la Gateway API** (Envoy Gateway 1.10.0, `argocd/apps/envoy-gateway.yaml`, vague -3).

- `GatewayClass` `fleetman-envoy` : la classe gérée par Envoy Gateway ;
- `Gateway` `fleetman-gateway` (`platform/gateway/gateway.yaml`) : écoute en HTTP sur le port 80 et n'accepte que les routes du namespace `fleetman` ;
- `HTTPRoute` `fleetman-web-app` (dans le chart de la web-app) : tout le trafic va au Service `fleetman-web-app`. La web-app relaie `/api/` vers l'api-gateway ;
- `EnvoyProxy` : 2 Pods Envoy sur 2 nœuds différents (+ PDB), et le Service `fleetman-gateway-envoy` en **NodePort 30080**, publié par kind sur `http://localhost:30080`. Sur kind, un LoadBalancer resterait `<pending>`. `externalTrafficPolicy: Cluster` : le control-plane, qui porte le port mais aucun Pod Envoy, relaie le trafic ;
- le contrôleur Envoy Gateway tourne aussi en 2 réplicas : avec un seul, si son nœud tombe, les proxys gardent une configuration périmée.

Tous les autres Services sont en `ClusterIP` : rien n'est joignable de l'extérieur sans passer par la Gateway.

Chemin d'une requête : `localhost:30080` → control-plane (NodePort) → Pod Envoy → web-app → api-gateway → position-tracker → MongoDB.

**NetworkPolicies** (`platform/network-policies/`) : par défaut, un namespace n'isole pas le réseau. On interdit tout le trafic entrant et sortant (`00-default-deny.yaml`, sauf le DNS), puis chaque flux nécessaire est autorisé **des deux côtés** : en sortie chez l'appelant et en entrée chez l'appelé (un fichier par composant).

| Source | Destination | Port |
|---|---|---|
| Pods Envoy (`envoy-gateway-system`) | web-app | 8080 |
| web-app | api-gateway | 8080 |
| api-gateway | position-tracker | 8080 |
| position-tracker | queue / mongodb | 61616 / 27017 |
| position-simulator | queue | 61616 |
| tous les Pods | DNS du cluster (`kube-dns`) | 53 UDP/TCP |

Les ports sont ceux des conteneurs, pas ceux des Services. La queue et MongoDB n'appellent personne ; le simulator n'est appelé par personne ; aucun Pod ne sort vers Internet.
### 6.6 GitOps avec Argo CD

**Principe** : tout ce qui tourne sur le cluster est décrit dans le dépôt, et on ne modifie jamais le cluster à la main. Argo CD, installé dans le cluster, lit la branche `main` et applique chaque commit.

**Installation** : chart Helm officiel `argo/argo-cd` en version figée **10.20.0**. Réglages (`bootstrap/argocd-values.yaml`) :

- Git est interrogé toutes les 30 s (`timeout.reconciliation`) ;
- un contrôle de santé des Applications, pour que chaque vague de déploiement attende que la précédente soit prête ;
- le dépôt OCI public d'Envoy Gateway (`docker.io/envoyproxy`) ;
- SSO (dex) et notifications désactivés.

Après l'installation, le mot de passe `admin` initial a été changé et son Secret supprimé. L'accès au dépôt privé est donné par commande (section 4) : aucun identifiant dans le dépôt.

**App of apps + ApplicationSet** : l'Application racine `root` (`bootstrap/root-app.yaml`) est le seul `kubectl apply`. Elle déploie le dossier `argocd/apps/`, qui contient les autres Applications. L'ApplicationSet `fleetman-charts` crée **une Application par dossier de `charts/`** (sauf `fleetman-lib`) : ajouter un composant, c'est ajouter un dossier.

| Vague | Application | Pourquoi dans cet ordre |
|---|---|---|
| -3 | `sealed-secrets`, `envoy-gateway` | installent les types `SealedSecret`, `Gateway`, `HTTPRoute` utilisés ensuite |
| -2 | `fleetman-platform` (dossier `platform/`) | namespace restricted, NetworkPolicies, Gateway et Secret MongoDB prêts avant les applications |
| -1 | `fleetman-charts` (ApplicationSet) | les 6 composants |

**Synchronisation automatique** sur toutes les Applications : `automated: { prune: true, selfHeal: true }`. La root app, la plateforme et les charts réessaient en cas d'échec temporaire (`retry`).

- **prune** : une ressource retirée du dépôt est supprimée du cluster ;
- **self-heal** : une modification faite à la main sur le cluster est annulée.

Les preuves sont en section 8.

## 7. Résistance à la perte d'un nœud worker

### Composants sans état

| Composant | Réplicas | Ce qui se passe si son nœud tombe |
|---|---|---|
| web-app, api-gateway, position-tracker | 2, sur des nœuds différents (+ PDB `minAvailable: 1`) | l'autre réplica continue de répondre ; un remplaçant est créé 30 s après `NotReady` |
| position-simulator | 1, sans PDB (il bloquerait le drain) | recréé 30 s après `NotReady` ; les positions reprennent ensuite |
| Pods Envoy, contrôleur Envoy Gateway | 2, sur des nœuds différents | la Gateway reste joignable |

La répartition vient de la `topologySpreadConstraint` de la library chart. Les 30 s viennent des tolérances `not-ready` et `unreachable` qu'elle ajoute (5 minutes par défaut).

Test : arrêt brutal de `fleetman-worker` (`docker stop`), qui portait un réplica de la web-app, de l'api-gateway et du tracker ainsi que le simulator. Pendant ce temps, une requête par seconde passe par la Gateway (`docs/ha-arret-worker.log`). Le nœud passe `NotReady` au bout de 51 s et les remplaçants arrivent au bout de 81 s. Il y a 12 échecs, tous avant le `NotReady` : tant que le nœud n'est pas déclaré perdu, ses Pods restent dans les Services et reçoivent encore une partie du trafic. Ensuite, toutes les requêtes passent, avant même l'arrivée des remplaçants. Les Pods du nœud arrêté restent `Terminating` jusqu'à son retour, car personne ne peut confirmer leur arrêt.

Un `kubectl drain` (maintenance planifiée) ne provoque aucun échec : les Pods sont évincés proprement et le PDB garde toujours un réplica disponible.

Après le retour du nœud, les Pods ne se répartissent pas d'eux-mêmes. On supprime un par un ceux qui sont regroupés (`kubectl delete pod`), et le Deployment les recrée sur le nœud libre. On n'utilise pas `kubectl rollout restart`, qu'Argo CD annulerait.

### Sort de MongoDB et de la queue

Test : arrêt brutal du worker qui porte MongoDB (`docker stop <worker>`), observation pendant 3 minutes, puis `docker start <worker>`.

| Composant | Ce qui se passe | Pourquoi |
|---|---|---|
| **MongoDB** | le Pod remplaçant reste `Pending` (« didn't match PersistentVolume's node affinity ») ; la web-app s'affiche mais l'API ne renvoie plus de positions ; au retour du nœud, MongoDB repart **sans perte de données** | le volume local-path est un dossier sur le disque de ce worker : il ne peut pas suivre le Pod sur un autre nœud |
| **queue** | recréée sur un autre worker après ≈ 80 s (30 s de tolérance après `NotReady`) ; les messages en cours sont perdus | données en `emptyDir` : les positions sont éphémères et réémises en continu par le simulator |

Conclusion : la persistance de MongoDB est assurée, pas sa haute disponibilité (1 seul réplica, volume lié à un nœud). C'est la limite du stockage local de kind (voir 6.3).

## 8. Preuves de fonctionnement

### Charts : helm lint sans erreur

Le script récupère la library chart (`helm dependency build`) puis lance `helm lint` sur chacun des 6 charts. Le seul message est une information (pas d'icône dans `Chart.yaml`), sans avertissement ni erreur :

```text
> .\scripts\lint-charts.ps1
==> Linting (...)\charts\fleetman-api-gateway
[INFO] Chart.yaml: icon is recommended

1 chart(s) linted, 0 chart(s) failed
==> Linting (...)\charts\fleetman-mongodb
[INFO] Chart.yaml: icon is recommended

1 chart(s) linted, 0 chart(s) failed
==> Linting (...)\charts\fleetman-position-simulator
[INFO] Chart.yaml: icon is recommended

1 chart(s) linted, 0 chart(s) failed
==> Linting (...)\charts\fleetman-position-tracker
[INFO] Chart.yaml: icon is recommended

1 chart(s) linted, 0 chart(s) failed
==> Linting (...)\charts\fleetman-queue
[INFO] Chart.yaml: icon is recommended

1 chart(s) linted, 0 chart(s) failed
==> Linting (...)\charts\fleetman-web-app
[INFO] Chart.yaml: icon is recommended

1 chart(s) linted, 0 chart(s) failed
```

### Application déployée

Sur le cluster du groupe (celui qui détient la clé Sealed Secrets), le 12/12 : les 10 Applications sont synchronisées et en bonne santé, les Pods répliqués sont sur des workers différents, et aucun Pod ne tourne sur le control-plane.

```text
> kubectl get nodes
NAME                     STATUS   ROLES           AGE   VERSION
fleetman-control-plane   Ready    control-plane   11d   v1.37.0
fleetman-worker          Ready    <none>          11d   v1.37.0
fleetman-worker2         Ready    <none>          11d   v1.37.0
fleetman-worker3         Ready    <none>          11d   v1.37.0

> kubectl get applications -n argocd
NAME                          SYNC STATUS   HEALTH STATUS
envoy-gateway                 Synced        Healthy
fleetman-api-gateway          Synced        Healthy
fleetman-mongodb              Synced        Healthy
fleetman-platform             Synced        Healthy
fleetman-position-simulator   Synced        Healthy
fleetman-position-tracker     Synced        Healthy
fleetman-queue                Synced        Healthy
fleetman-web-app              Synced        Healthy
root                          Synced        Healthy
sealed-secrets                Synced        Healthy

> kubectl get pods -n fleetman -o wide
NAME                                           READY   STATUS    RESTARTS      AGE     IP           NODE
fleetman-api-gateway-744d8fb64d-7wvgz          1/1     Running   1 (13m ago)   2d23h   10.244.2.5   fleetman-worker3
fleetman-api-gateway-744d8fb64d-7x2tm          1/1     Running   1 (13m ago)   2d23h   10.244.1.6   fleetman-worker2
fleetman-mongodb-6fcdbdb6c9-nt58g              1/1     Running   1 (13m ago)   2d23h   10.244.3.7   fleetman-worker
fleetman-position-simulator-6774b95bfc-m4bw5   1/1     Running   1 (13m ago)   2d23h   10.244.1.4   fleetman-worker2
fleetman-position-tracker-6d85785d78-k6vh9     1/1     Running   0             2m11s   10.244.2.8   fleetman-worker3
fleetman-position-tracker-6d85785d78-xzqlv     1/1     Running   0             2m24s   10.244.1.9   fleetman-worker2
fleetman-queue-7cb5fbd6bf-47qml                1/1     Running   1 (13m ago)   2d23h   10.244.2.3   fleetman-worker3
fleetman-web-app-5497ddbf4-jww9m               1/1     Running   2 (12m ago)   2d23h   10.244.1.5   fleetman-worker2
fleetman-web-app-5497ddbf4-szj6m               1/1     Running   2 (12m ago)   2d23h   10.244.3.8   fleetman-worker
```

Les redémarrages (`RESTARTS`) viennent d'un arrêt de Docker Desktop : au retour, Kubernetes a relancé tous les conteneurs sans intervention.

Argo CD : les 10 Applications sont `Synced` et `Healthy` :

![Argo CD, Applications 1 à 8](docs/img/argoCD1.png)

![Argo CD, Applications 7 à 10](docs/img/argoCD2.png)

La web-app sur http://localhost:30080, à travers la Gateway :

![Web-app Fleetman](docs/img/Application.png)

### GitOps : un commit déploie un changement

Le commit `56b1e99` passe `replicaCount` de 2 à 3 dans `charts/fleetman-web-app/values.yaml`, sans aucune commande sur le cluster. Il est poussé à 18:07 ; Argo CD le déploie à 18:08:02 (17:08:02 UTC) :

```text
> git log --oneline -1 -- charts/fleetman-web-app/values.yaml
56b1e99 test(gitops): passe web-app à 3 réplicas pour prouver le déploiement par commit

> kubectl get application fleetman-web-app -n argocd -o jsonpath='{range .status.history[*]}{.revision}  {.deployedAt}{"\n"}{end}'
d14c1260744a17381cd3b47843c23f61ee2ec93d  2026-12-09T16:54:32Z
56b1e99ee453957601420c3a9b65a3bbcd023b9b  2026-12-09T17:08:02Z

> kubectl get deployment fleetman-web-app -n fleetman
NAME               READY   UP-TO-DATE   AVAILABLE   AGE
fleetman-web-app   3/3     3            3           2d23h
```

Le retour à 2 réplicas a été fait de la même façon, par un commit (`28be351`) :

```text
> kubectl get application fleetman-web-app -n argocd
NAME               SYNC     HEALTH    REVISION
fleetman-web-app   Synced   Healthy   85ae81b2aa6c9b7c7d7d3ab1d3256d8e677f3b8c

> kubectl get deployment fleetman-web-app -n fleetman
NAME               READY   UP-TO-DATE   AVAILABLE   AGE
fleetman-web-app   2/2     2            2           2d23h
```

### GitOps : une modification manuelle est corrigée (self-heal)

On passe l'api-gateway à 5 réplicas à la main, puis on supprime une NetworkPolicy. Argo CD remet les deux dans l'état décrit par Git :

```text
> kubectl scale deployment fleetman-api-gateway -n fleetman --replicas=5   # 18:04:41
deployment.apps/fleetman-api-gateway scaled
18:04:43  replicas demandés = 2
18:04:45  replicas demandés = 2

> kubectl delete networkpolicy mongodb -n fleetman   # 18:04:50
networkpolicy.networking.k8s.io "mongodb" deleted from fleetman namespace
> kubectl get networkpolicy mongodb -n fleetman      # 18:05:02
NAME      POD-SELECTOR                              AGE
mongodb   app.kubernetes.io/name=fleetman-mongodb   12s
```

Le nombre de réplicas revient à 2 en moins de 2 s, et la NetworkPolicy est recréée en 12 s.

### GitOps : une ressource retirée du dépôt est supprimée (prune)

Le commit `85ae81b` ajoute une ConfigMap de test `platform/demo-prune.yaml` ; Argo CD la crée :

```text
> kubectl get configmap demo-prune -n fleetman
NAME         DATA   AGE
demo-prune   1      35s
```

Le commit `c89e8a5` retire le fichier du dépôt ; Argo CD supprime la ConfigMap du cluster :

```text
> kubectl get application fleetman-platform -n argocd
NAME                SYNC     HEALTH    REVISION
fleetman-platform   Synced   Healthy   c89e8a5cf66ae061b81f8ca406c0605dbe22c5b3

> kubectl get configmap demo-prune -n fleetman
Error from server (NotFound): configmaps "demo-prune" not found
```

### Perte d'un worker

Arrêt brutal de `fleetman-worker` à 22:36:16, avec une requête par seconde à travers la Gateway (délai de 3 s). Tous les échecs ont lieu avant le passage du nœud en `NotReady` (22:37:07) :

```text
> Select-String ECHEC docs/ha-arret-worker.log
docs\ha-arret-worker.log:18:22:36:23 ECHEC
docs\ha-arret-worker.log:19:22:36:24 ECHEC
docs\ha-arret-worker.log:20:22:36:28 ECHEC
docs\ha-arret-worker.log:21:22:36:32 ECHEC
docs\ha-arret-worker.log:22:22:36:37 ECHEC
docs\ha-arret-worker.log:23:22:36:41 ECHEC
docs\ha-arret-worker.log:24:22:36:45 ECHEC
docs\ha-arret-worker.log:25:22:36:49 ECHEC
docs\ha-arret-worker.log:26:22:36:53 ECHEC
docs\ha-arret-worker.log:27:22:36:57 ECHEC
docs\ha-arret-worker.log:29:22:37:03 ECHEC
docs\ha-arret-worker.log:30:22:37:07 ECHEC
```

Pendant la panne, les réplicas perdus ont été recréés sur les deux autres workers :

```text
> kubectl get pods -n fleetman -o wide
NAME                                           READY   STATUS        RESTARTS   AGE    IP            NODE               NOMINATED NODE   READINESS GATES
fleetman-api-gateway-744d8fb64d-2fpll          1/1     Running       0          107s   10.244.2.10   fleetman-worker3   <none>           <none>
fleetman-api-gateway-744d8fb64d-p52lf          1/1     Running       0          14m    10.244.3.8    fleetman-worker2   <none>           <none>
fleetman-api-gateway-744d8fb64d-vr549          1/1     Terminating   0          14m    10.244.1.9    fleetman-worker    <none>           <none>
fleetman-position-tracker-5f6b79b4cd-2r9dr     1/1     Terminating   0          14m    10.244.1.7    fleetman-worker    <none>           <none>
fleetman-position-tracker-5f6b79b4cd-qzp8t     1/1     Running       0          14m    10.244.2.7    fleetman-worker3   <none>           <none>
fleetman-position-tracker-5f6b79b4cd-rqtzv     1/1     Running       0          107s   10.244.3.11   fleetman-worker2   <none>           <none>
(...)
```

Drain de `fleetman-worker3`, avec la même boucle de requêtes (`docs/ha-drain.log`) :

```text
> kubectl drain fleetman-worker3 --ignore-daemonsets --delete-emptydir-data
node/fleetman-worker3 cordoned
Warning: ignoring DaemonSet-managed Pods: kube-system/kindnet-kl7pg, kube-system/kube-proxy-rjncl
evicting pod argocd/argocd-repo-server-76c687f9cf-glxrs
evicting pod argocd/argocd-redis-7844f8bd47-zcpjf
evicting pod fleetman/fleetman-api-gateway-744d8fb64d-2fpll
evicting pod fleetman/fleetman-position-tracker-5f6b79b4cd-qzp8t
evicting pod envoy-gateway-system/envoy-fleetman-fleetman-gateway-31b1028c-855cf58b48-6tlk9
evicting pod envoy-gateway-system/envoy-gateway-88496f9d9-4zq7w
evicting pod fleetman/fleetman-queue-7cb5fbd6bf-w5krj
evicting pod fleetman/fleetman-web-app-5497ddbf4-z525s
pod/fleetman-api-gateway-744d8fb64d-2fpll evicted
pod/argocd-redis-7844f8bd47-zcpjf evicted
pod/argocd-repo-server-76c687f9cf-glxrs evicted
pod/fleetman-queue-7cb5fbd6bf-w5krj evicted
pod/envoy-gateway-88496f9d9-4zq7w evicted
pod/fleetman-position-tracker-5f6b79b4cd-qzp8t evicted
pod/fleetman-web-app-5497ddbf4-z525s evicted
pod/envoy-fleetman-fleetman-gateway-31b1028c-855cf58b48-6tlk9 evicted
node/fleetman-worker3 drained

> Select-String ECHEC docs/ha-drain.log
> (Get-Content docs/ha-drain.log).Count
49
```

### Persistance de MongoDB

On écrit un document témoin dans MongoDB, on supprime le Pod, et le nouveau Pod retrouve le document sur le même volume (`mongosh test ...` désigne `mongosh test -u $MONGO_INITDB_ROOT_USERNAME -p $MONGO_INITDB_ROOT_PASSWORD --authenticationDatabase admin --quiet` : les identifiants sont lus dans le Pod, jamais affichés).

```text
> kubectl get pvc,pods -n fleetman -l app.kubernetes.io/name=fleetman-mongodb -o wide
NAME                                          STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS
persistentvolumeclaim/fleetman-mongodb-data   Bound    pvc-0ad42ffd-5136-4da6-a7ca-566b2a141a83   1Gi        RWO            standard
NAME                                    READY   STATUS    RESTARTS      AGE   IP           NODE
pod/fleetman-mongodb-6fcdbdb6c9-nt58g   1/1     Running   1 (61m ago)   3d    10.244.3.7   fleetman-worker

> 'db.preuve.insertOne({ message: "persistance MongoDB", date: new Date() }); db.vehiclePosition.countDocuments()' | kubectl exec -i -n fleetman deploy/fleetman-mongodb -- sh -c 'mongosh test ...'
160620

> kubectl delete pod -n fleetman -l app.kubernetes.io/name=fleetman-mongodb          # 18:36:22
pod "fleetman-mongodb-6fcdbdb6c9-nt58g" deleted from fleetman namespace
> kubectl wait --for=condition=Ready pod -n fleetman -l app.kubernetes.io/name=fleetman-mongodb --timeout=180s
pod/fleetman-mongodb-6fcdbdb6c9-7nztg condition met

> kubectl get pvc,pods -n fleetman -l app.kubernetes.io/name=fleetman-mongodb -o wide
NAME                                          STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS
persistentvolumeclaim/fleetman-mongodb-data   Bound    pvc-0ad42ffd-5136-4da6-a7ca-566b2a141a83   1Gi        RWO            standard
NAME                                    READY   STATUS    RESTARTS   AGE   IP           NODE
pod/fleetman-mongodb-6fcdbdb6c9-7nztg   1/1     Running   0          6s    10.244.3.9   fleetman-worker

> 'db.vehiclePosition.countDocuments()' | kubectl exec -i -n fleetman deploy/fleetman-mongodb -- sh -c 'mongosh test ...'
160621
> 'db.preuve.find()' | kubectl exec -i -n fleetman deploy/fleetman-mongodb -- sh -c 'mongosh test ...'
[
  {
    _id: ObjectId('6b1d8615d98d6dad418bf6bd'),
    message: 'persistance MongoDB',
    date: ISODate('2026-12-12T17:36:21.980Z')
  }
]
```

Le Pod a changé (`nt58g` → `7nztg`), mais le PVC et le volume sont les mêmes. Le document témoin, écrit à 18:36:21 (17:36:21 UTC) juste avant la suppression, est retrouvé, et les 160 620 positions aussi. Les données survivent à la suppression du Pod grâce au PVC. C'est de la **persistance**, pas de la haute disponibilité : le volume reste lié à `fleetman-worker` (voir 6.3 et 7).

### Profil restricted, non-root, lecture seule

Un Pod qui tourne en root est refusé par le namespace `fleetman` :

```text
> kubectl run root-test -n fleetman --image=nginx:1.27
Error from server (Forbidden): pods "root-test" is forbidden: violates PodSecurity "restricted:latest": allowPrivilegeEscalation != false (...), unrestricted capabilities (...), runAsNonRoot != true (...), seccompProfile (...)
```

Aucun Pod existant ne viole le profil (changer la version force Kubernetes à réévaluer les Pods ; aucun `Warning`) :

```text
> kubectl label --dry-run=server --overwrite namespace fleetman pod-security.kubernetes.io/enforce-version=v1.37
namespace/fleetman labeled (server dry run)
```

La web-app tourne avec l'utilisateur `nginx` (UID 100), sur un système de fichiers en lecture seule :

```text
> kubectl exec -n fleetman deploy/fleetman-web-app -- id
uid=100(nginx) gid=101(nginx) groups=100(users),101(nginx)
> kubectl exec -n fleetman deploy/fleetman-web-app -- touch /etc/test
touch: /etc/test: Read-only file system
command terminated with exit code 1
```

### NetworkPolicies : tout interdit sauf les flux nécessaires

Depuis un Pod web-app, seul l'appel à l'api-gateway passe ; MongoDB, la queue et Internet sont bloqués :

```text
> kubectl exec -n fleetman deploy/fleetman-web-app -- wget -T 3 -qO- http://fleetman-api-gateway:8080/
<p>Fleetman API Gateway at 2023 EditionWed Dec 09 16:33:46 UTC 2026</p>
> kubectl exec -n fleetman deploy/fleetman-web-app -- nc -z -w 3 fleetman-mongodb 27017
command terminated with exit code 1
> kubectl exec -n fleetman deploy/fleetman-web-app -- nc -z -w 3 fleetman-queue 61616
command terminated with exit code 1
> kubectl exec -n fleetman deploy/fleetman-web-app -- wget -T 3 -qO- http://example.com
wget: download timed out
command terminated with exit code 1
```

Avec les NetworkPolicies en place, l'application reste accessible sur http://localhost:30080 et l'API renvoie des positions à jour.

### Gateway, seul point d'entrée

```text
> kubectl get gateway,httproute -n fleetman
NAME                                                 CLASS            ADDRESS      PROGRAMMED   AGE
gateway.gateway.networking.k8s.io/fleetman-gateway   fleetman-envoy   172.19.0.8   True         16m

NAME                                                   HOSTNAMES   AGE
httproute.gateway.networking.k8s.io/fleetman-web-app               15m
```

Seul le Service d'Envoy est exposé hors du cluster (tous les autres sont en `ClusterIP`) :

```text
> kubectl get svc -A --field-selector spec.type=NodePort
NAMESPACE              NAME                     TYPE       CLUSTER-IP     EXTERNAL-IP   PORT(S)        AGE
envoy-gateway-system   fleetman-gateway-envoy   NodePort   10.96.48.210   <none>        80:30080/TCP   16m
```