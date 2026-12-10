#!/bin/bash
# =============================================================================
#  changer_domaine.sh — remplace l'ancien domaine par le nouveau, partout :
#    • toutes les applications (code, docker-compose.yml, gabarits, scripts)
#    • la configuration de la VM : Caddy, tableau de bord /srv/dashboard, crontab
#    • Nextcloud (trusted_domains + overwrite.cli.url), si un conteneur est trouvé
#  puis reconstruit les applications modifiées et recharge Caddy.
#
#  Usage (en root, sur la VM) :   bash changer_domaine.sh
#  Le script DEMANDE l'ancien et le nouveau domaine, avec http:// ou https://.
#  Il affiche d'abord ce qu'il va changer et attend votre confirmation.
#  Une sauvegarde de chaque fichier modifié est faite avant tout changement.
#
#  Dossiers analysés (modifiables avant de lancer) :
#    DOSSIERS="/opt/apps/dtech /etc/caddy /srv/dashboard" bash changer_domaine.sh
#  Simulation sans rien modifier :
#    SIMULATION=1 bash changer_domaine.sh
# =============================================================================
set -u

APPS_DIR="${APPS_DIR:-/opt/apps/dtech}"
DOSSIERS="${DOSSIERS:-$APPS_DIR /etc/caddy /srv/dashboard}"
SIMULATION="${SIMULATION:-0}"
SAUVEGARDE_DIR="${SAUVEGARDE_DIR:-/root/sauvegardes-domaine}"
EXCLURE_DIRS=(.git __pycache__ node_modules venv .venv uploads)
EXCLURE_FICHIERS=('*.db' '*.db-wal' '*.db-shm' '*.sqlite' '*.tgz' '*.tar' '*.tar.gz' '*.zip' '*.png' '*.jpg' '*.jpeg' '*.pdf' '*.ico' '*.pyc' '*.bak' '*.bak.*' '*.log')

ROUGE='\033[0;31m'; VERT='\033[0;32m'; JAUNE='\033[1;33m'; BLEU='\033[0;34m'; FIN='\033[0m'
info()  { echo -e "${BLEU}➜${FIN} $*"; }
ok()    { echo -e "${VERT}✔${FIN} $*"; }
alerte(){ echo -e "${JAUNE}⚠${FIN} $*"; }
erreur(){ echo -e "${ROUGE}✘${FIN} $*" >&2; }

# ---------- 1. Saisie et contrôle des domaines ----------
lire_url() {   # $1 = invite ; renvoie une URL http(s)://hôte sans « / » final
  local url
  while true; do
    read -r -p "$1" url
    url="${url%/}"; url="${url// /}"
    if [[ "$url" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]]; then echo "$url"; return; fi
    erreur "Format attendu : http://exemple.tn ou https://exemple.tn (sans chemin)" >&2
  done
}

echo -e "${BLEU}═══════════ Changement de domaine ═══════════${FIN}"
ANCIENNE=$(lire_url "Ancien domaine (avec http:// ou https://) : ")
NOUVELLE=$(lire_url "Nouveau domaine (avec http:// ou https://) : ")

ANCIEN_HOTE="${ANCIENNE#*://}"
NOUVEL_HOTE="${NOUVELLE#*://}"
if [[ "$ANCIEN_HOTE" == "$NOUVEL_HOTE" && "$ANCIENNE" == "$NOUVELLE" ]]; then
  erreur "L'ancien et le nouveau domaine sont identiques."; exit 1
fi

# Échappement pour sed (points, barres…)
echap() { printf '%s' "$1" | sed -e 's/[.[\*^$/&|]/\\&/g'; }
A_HOTE_RE=$(echap "$ANCIEN_HOTE")
N_URL_SED=$(printf '%s' "$NOUVELLE" | sed -e 's/[&|\\]/\\&/g')
N_HOTE_SED=$(printf '%s' "$NOUVEL_HOTE" | sed -e 's/[&|\\]/\\&/g')

echo
info "Ancien : ${ANCIENNE}  (hôte : ${ANCIEN_HOTE})"
info "Nouveau : ${NOUVELLE}  (hôte : ${NOUVEL_HOTE})"
info "Règle : http(s)://${ANCIEN_HOTE} → ${NOUVELLE}, puis ${ANCIEN_HOTE} seul → ${NOUVEL_HOTE}"
info "Les adresses e-mail (@domaine-parent) ne sont modifiées que si elles contiennent exactement ${ANCIEN_HOTE}."

# ---------- 2. Recherche ----------
GREP_OPTS=(-rIl -F)
for d in "${EXCLURE_DIRS[@]}"; do GREP_OPTS+=(--exclude-dir="$d"); done
for f in "${EXCLURE_FICHIERS[@]}"; do GREP_OPTS+=(--exclude="$f"); done

FICHIERS=()
for dossier in $DOSSIERS; do
  [ -e "$dossier" ] || { alerte "Dossier absent, ignoré : $dossier"; continue; }
  while IFS= read -r f; do FICHIERS+=("$f"); done < <(grep "${GREP_OPTS[@]}" -- "$ANCIEN_HOTE" "$dossier" 2>/dev/null)
done

CRON_A_CHANGER=0
if command -v crontab >/dev/null 2>&1 && crontab -l 2>/dev/null | grep -qF -- "$ANCIEN_HOTE"; then CRON_A_CHANGER=1; fi

echo
if [ ${#FICHIERS[@]} -eq 0 ] && [ $CRON_A_CHANGER -eq 0 ]; then
  ok "Aucune occurrence de ${ANCIEN_HOTE} trouvée dans : $DOSSIERS"
else
  info "Fichiers contenant ${ANCIEN_HOTE} :"
  for f in "${FICHIERS[@]}"; do
    printf '   %3s × %s\n' "$(grep -oF -- "$ANCIEN_HOTE" "$f" | wc -l)" "$f"
  done
  [ $CRON_A_CHANGER -eq 1 ] && echo "     ↳ crontab de $(whoami)"
fi

# Nextcloud (conteneur Docker)
NC_CONTENEUR=""
if command -v docker >/dev/null 2>&1; then
  NC_CONTENEUR=$(docker ps --format '{{.Names}} {{.Image}}' 2>/dev/null \
    | awk 'tolower($2) ~ /nextcloud/ && tolower($1) !~ /(cron|db|redis|proxy|notify|push)/ {print $1; exit}')
fi
[ -n "$NC_CONTENEUR" ] && info "Conteneur Nextcloud détecté : ${NC_CONTENEUR} (trusted_domains et overwrite.cli.url seront mis à jour)"

if [ "$SIMULATION" = "1" ]; then echo; ok "SIMULATION : rien n'a été modifié."; exit 0; fi
if [ ${#FICHIERS[@]} -eq 0 ] && [ $CRON_A_CHANGER -eq 0 ] && [ -z "$NC_CONTENEUR" ]; then exit 0; fi

echo
read -r -p "Appliquer ces changements ? (oui/non) : " rep
[[ "$rep" =~ ^(o|oui|y|yes)$ ]] || { alerte "Annulé, rien n'a été modifié."; exit 0; }

# ---------- 3. Sauvegarde ----------
HORO=$(date +%F_%H%M%S)
mkdir -p "$SAUVEGARDE_DIR"
ARCHIVE="$SAUVEGARDE_DIR/avant-domaine-$HORO.tar.gz"
if [ ${#FICHIERS[@]} -gt 0 ]; then
  tar czf "$ARCHIVE" -P "${FICHIERS[@]}" 2>/dev/null && ok "Sauvegarde : $ARCHIVE  (restaurer : tar xzf $ARCHIVE -P)"
fi

# ---------- 4. Remplacement dans les fichiers ----------
APPS_MODIFIEES=()
CADDY_MODIFIE=0
for f in "${FICHIERS[@]}"; do
  sed -i -E \
    -e "s#https?://${A_HOTE_RE}#${N_URL_SED}#g" \
    -e "s#${A_HOTE_RE}#${N_HOTE_SED}#g" "$f"
  ok "modifié : $f"
  case "$f" in
    "$APPS_DIR"/*) app="${f#"$APPS_DIR"/}"; app="${app%%/*}"
                   [ -f "$APPS_DIR/$app/docker-compose.yml" ] && [[ ! " ${APPS_MODIFIEES[*]} " =~ " $app " ]] && APPS_MODIFIEES+=("$app") ;;
    /etc/caddy/*)  CADDY_MODIFIE=1 ;;
  esac
done

# crontab
if [ $CRON_A_CHANGER -eq 1 ]; then
  crontab -l > "$SAUVEGARDE_DIR/crontab-$HORO.txt"
  crontab -l | sed -E -e "s#https?://${A_HOTE_RE}#${N_URL_SED}#g" -e "s#${A_HOTE_RE}#${N_HOTE_SED}#g" | crontab -
  ok "crontab mise à jour (ancienne copie : $SAUVEGARDE_DIR/crontab-$HORO.txt)"
fi

# ---------- 5. Nextcloud ----------
if [ -n "$NC_CONTENEUR" ]; then
  occ() { docker exec -u www-data "$NC_CONTENEUR" php occ "$@"; }
  if occ config:system:get trusted_domains >/dev/null 2>&1; then
    if occ config:system:get trusted_domains | grep -qxF -- "$NOUVEL_HOTE"; then
      ok "Nextcloud : ${NOUVEL_HOTE} déjà dans trusted_domains"
    else
      n=$(occ config:system:get trusted_domains | wc -l)
      occ config:system:set trusted_domains "$n" --value="$NOUVEL_HOTE" >/dev/null && ok "Nextcloud : ${NOUVEL_HOTE} ajouté à trusted_domains"
    fi
    occ config:system:set overwrite.cli.url --value="$NOUVELLE" >/dev/null && ok "Nextcloud : overwrite.cli.url = ${NOUVELLE}"
    if occ config:system:get overwritehost >/dev/null 2>&1; then
      occ config:system:set overwritehost --value="$NOUVEL_HOTE" >/dev/null && ok "Nextcloud : overwritehost = ${NOUVEL_HOTE}"
    fi
    proto="${NOUVELLE%%://*}"
    if occ config:system:get overwriteprotocol >/dev/null 2>&1; then
      occ config:system:set overwriteprotocol --value="$proto" >/dev/null && ok "Nextcloud : overwriteprotocol = ${proto}"
    fi
  else
    alerte "Nextcloud : impossible d'exécuter occ dans ${NC_CONTENEUR} — mettez trusted_domains à jour à la main."
  fi
fi

# ---------- 6. Caddy ----------
if [ $CADDY_MODIFIE -eq 1 ] && command -v caddy >/dev/null 2>&1; then
  if caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1; then
    systemctl reload caddy 2>/dev/null || caddy reload --config /etc/caddy/Caddyfile
    ok "Caddy rechargé"
  else
    erreur "Le Caddyfile ne passe pas la validation : Caddy n'a PAS été rechargé."
    erreur "Vérifiez avec : caddy validate --config /etc/caddy/Caddyfile   (sauvegarde : $ARCHIVE)"
  fi
fi

# ---------- 7. Reconstruction des applications modifiées ----------
if [ ${#APPS_MODIFIEES[@]} -gt 0 ] && command -v docker >/dev/null 2>&1; then
  echo
  info "Applications à reconstruire : ${APPS_MODIFIEES[*]}"
  read -r -p "Reconstruire maintenant ? (oui/non) : " rep
  if [[ "$rep" =~ ^(o|oui|y|yes)$ ]]; then
    docker network inspect dokploy-network >/dev/null 2>&1 || docker network create dokploy-network >/dev/null
    for app in "${APPS_MODIFIEES[@]}"; do
      echo -e "${BLEU}=== $app ===${FIN}"
      (cd "$APPS_DIR/$app" && docker compose up -d --build --force-recreate) && ok "$app redémarrée" || erreur "$app : échec (voir docker logs)"
    done
  else
    alerte "Pensez à lancer : docker compose up -d --build dans chaque dossier modifié."
  fi
fi

echo
ok "Terminé. Ancien : ${ANCIENNE}  →  Nouveau : ${NOUVELLE}"
info "À vérifier hors de ce script : le DNS de ${NOUVEL_HOTE} doit pointer vers cette VM."
