# Fleetman sur Kubernetes – projet 4KUBE

Dépôt distant : https://github.com/RiiBlue/4KUBE (privé, accès en lecture donné à l'enseignant)
Équipe : Evan Gesret, Antoine Julien, Martin Crocquevieille, Andrea Coustenoble 

## 1. Architecture
## 2. Organisation du dépôt et des charts
## 3. Prérequis (outils et versions figées)
## 4. Procédure : d'un cluster vide à l'application
## 5. Modifier l'application (ex. changer une image)

Toute modification passe par Git : Argo CD surveille la branche `main` et applique chaque commit (vérification toutes les 30 s, `timeout.reconciliation`). Une modification faite à la main avec `kubectl` est annulée par le self-heal.

Exemple : passer le position-tracker à une nouvelle version d'image.

1. Récupérer la dernière version du dépôt : `git pull`.
2. Dans `charts/fleetman-position-tracker/values.yaml`, changer le tag (toujours une version figée, jamais `latest`) :
   ```yaml
   image:
     repository: supinfo4kube/position-tracker
     tag: "1.1.0"   # remplacer par la nouvelle version
   ```
   Même principe pour le nombre de réplicas (`replicaCount`) ou une variable d'environnement (`env`).
3. Vérifier les charts : `.\scripts\lint-charts.ps1` (Windows) ou `./scripts/lint-charts.sh` (macOS/Linux).
4. Commiter et pousser :
   ```bash
   git commit -am "feat(tracker): passe le position-tracker en version x.y.z"
   git push
   ```
5. Argo CD déploie le changement en 30 s au plus (ou immédiatement avec *Refresh* dans l'interface). Le Deployment remplace les Pods progressivement (rolling update) : un nouveau Pod doit être prêt avant que l'ancien soit arrêté, le service reste disponible.
6. Vérifier :
   ```bash
   kubectl get application fleetman-position-tracker -n argocd
   kubectl get pods -n fleetman -l app.kubernetes.io/name=fleetman-position-tracker
   ```

**Retour arrière** : `git revert <commit>` puis `git push` ; Argo CD redéploie la version précédente.
## 6. Choix techniques
### 6.1 Library chart et charts
### 6.2 Configuration des microservices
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
### 6.5 Réseau : NetworkPolicies et Gateway API
### 6.6 GitOps avec Argo CD
## 7. Résistance à la perte d'un nœud worker

### Sort de MongoDB et de la queue

Test : arrêt brutal du worker qui porte MongoDB (`docker stop <worker>`), observation pendant 3 minutes, puis `docker start <worker>`.

| Composant | Ce qui se passe | Pourquoi |
|---|---|---|
| **MongoDB** | le Pod remplaçant reste `Pending` (« didn't match PersistentVolume's node affinity ») ; la web-app s'affiche mais l'API ne renvoie plus de positions ; au retour du nœud, MongoDB repart **sans perte de données** | le volume local-path est un dossier sur le disque de ce worker : il ne peut pas suivre le Pod sur un autre nœud |
| **queue** | recréée sur un autre worker après ≈ 80 s (30 s de tolérance après `NotReady`) ; les messages en cours sont perdus | données en `emptyDir` : les positions sont éphémères et réémises en continu par le simulator |

Conclusion : la persistance de MongoDB est assurée, pas sa haute disponibilité (1 seul réplica, volume lié à un nœud). C'est la limite du stockage local de kind (voir 6.3).

## 8. Preuves de fonctionnement