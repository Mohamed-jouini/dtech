#!/bin/bash
# =============================================================================
#  changer_domaine.sh — adapte une VM à son nouveau domaine ET à sa nouvelle adresse IP.
#
#  Le script DÉTECTE LUI-MÊME les anciens domaines et les anciennes adresses encore écrits
#  dans la configuration (Caddy, Nextcloud, applications). Il peut y en avoir plusieurs à la
#  fois — par exemple « avocat » dans Nextcloud et les applications, « avocat4 » dans Caddy —
#  et il les remplace tous :
#    • applications (code, docker-compose.yml, .env, gabarits, scripts)
#    • Caddy, tableau de bord /srv/dashboard, crontab
#    • pile Docker de Nextcloud (OVERWRITEHOST, OVERWRITECLIURL, NEXTCLOUD_TRUSTED_DOMAINS…)
#    • réglages Nextcloud (domaines de confiance nettoyés, adresse principale)
#  puis il recrée Nextcloud, recharge Caddy, corrige une éventuelle boucle de redirections,
#  reconstruit les applications modifiées et VÉRIFIE le résultat.
#
#  Usage (en root, sur la VM) :   bash changer_domaine.sh
#  Il demande seulement le NOUVEAU domaine (avec http:// ou https://) ; le reste est proposé :
#  il suffit d'appuyer sur Entrée. Il affiche ce qu'il va changer et attend votre confirmation.
#  Chaque fichier modifié est sauvegardé avant tout changement.
#
#  À RELANCER après chaque mise à jour des applications (git pull + rsync) : la copie remet
#  dans les applications le domaine du dépôt ; le script le remplace de nouveau.
#
#  Simulation sans rien modifier :   SIMULATION=1 bash changer_domaine.sh
#  Autres dossiers à analyser :      DOSSIERS="/opt/apps/dtech /etc/caddy /srv/dashboard" bash changer_domaine.sh
# =============================================================================
set -u

APPS_DIR="${APPS_DIR:-/opt/apps/dtech}"
DOSSIERS="${DOSSIERS:-$APPS_DIR /etc/caddy /srv/dashboard}"
CADDYFILE="${CADDYFILE:-/etc/caddy/Caddyfile}"
SIMULATION="${SIMULATION:-0}"
SAUVEGARDE_DIR="${SAUVEGARDE_DIR:-/root/sauvegardes-domaine}"
MEMOIRE="${MEMOIRE:-/etc/dtech-domaine}"          # dernier domaine choisi, proposé la fois suivante
MOI="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
EXCLURE_DIRS=(.git __pycache__ node_modules venv .venv uploads)
EXCLURE_FICHIERS=('*.db' '*.db-wal' '*.db-shm' '*.sqlite' '*.tgz' '*.tar' '*.tar.gz' '*.zip' '*.png' '*.jpg' '*.jpeg' '*.pdf' '*.ico' '*.pyc' '*.bak' '*.bak*' '*.ancien' '*.old' '*.orig' '*.avant-*' '*.nouveau' '*.log' 'changer_domaine.sh')

ROUGE='\033[0;31m'; VERT='\033[0;32m'; JAUNE='\033[1;33m'; BLEU='\033[0;34m'; FIN='\033[0m'
info()  { echo -e "${BLEU}➜${FIN} $*"; }
ok()    { echo -e "${VERT}✔${FIN} $*"; }
alerte(){ echo -e "${JAUNE}⚠${FIN} $*"; }
erreur(){ echo -e "${ROUGE}✘${FIN} $*" >&2; }
oui()   { [[ "$1" =~ ^(o|oui|y|yes|O|OUI|Oui)$ ]]; }
non()   { [[ "$1" =~ ^(-|non|n|no|aucun|aucune)$ ]]; }
dans()  { local x="$1"; shift; local e; for e in "$@"; do [ "$e" == "$x" ] && return 0; done; return 1; }

# ---------- Outils ----------
ip_valide() {
  [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  local i; for i in 1 2 3 4; do [ "${BASH_REMATCH[$i]}" -le 255 ] || return 1; done
}
# adresses internes (Docker 172.16–172.31, boucle locale, lien local) : jamais l'adresse d'une VM sur le réseau
est_interne() { [[ "$1" =~ ^127\. || "$1" =~ ^172\.(1[6-9]|2[0-9]|3[01])\. || "$1" =~ ^169\.254\. || "$1" == "0.0.0.0" ]]; }
est_domaine() { [[ "$1" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] && ! ip_valide "$1"; }
# nom d'hôte seul : sans protocole, chemin, port, guillemets ni ponctuation
hote_de() { local x="${1#*://}"; x="${x%%/*}"; x="${x%%:*}"; x="${x//[\"\',;\]\[\\]/}"; printf '%s' "$x"; }
echap() { printf '%s' "$1" | sed -e 's/[.[\*^$/&|()+?{}]/\\&/g'; }
lire_url() {   # $1 = invite, $2 = valeur proposée ; renvoie une URL http(s)://hôte sans « / » final
  local url
  while true; do
    read -r -p "$1" url
    url="${url%/}"; url="${url// /}"
    [ -z "$url" ] && url="${2:-}"
    if [[ "$url" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]]; then echo "$url"; return; fi
    erreur "Format attendu : http://exemple.tn ou https://exemple.tn (sans chemin)"
  done
}

GREP_OPTS=(-rIlE)
for d in "${EXCLURE_DIRS[@]}"; do GREP_OPTS+=(--exclude-dir="$d"); done
for f in "${EXCLURE_FICHIERS[@]}"; do GREP_OPTS+=(--exclude="$f"); done

# ---------- 1. Nouveau domaine ----------
echo -e "${BLEU}═══════════ Changement de domaine et d'adresse IP ═══════════${FIN}"
DERNIER=""; [ -f "$MEMOIRE" ] && DERNIER=$(head -1 "$MEMOIRE" 2>/dev/null | tr -d '[:space:]')
[[ "$DERNIER" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || DERNIER=""
NOUVELLE=$(lire_url "Nouveau domaine de cette VM (avec http:// ou https://)${DERNIER:+ [$DERNIER]} : " "$DERNIER")
NOUVEAU_PROTO="${NOUVELLE%%://*}"
NOUVEL_HOTE="${NOUVELLE#*://}"          # hôte, avec le port s'il y en a un
NOUVEAU_NOM="${NOUVEL_HOTE%%:*}"        # hôte seul

# ---------- 2. Nextcloud : conteneur et fichiers de sa pile Docker ----------
# L'image Nextcloud lit OVERWRITEHOST, OVERWRITECLIURL, NEXTCLOUD_TRUSTED_DOMAINS… dans son
# docker-compose.yml / .env : ces variables PRIMENT sur les réglages faits par occ. Si l'ancien
# domaine y reste, Nextcloud continue de rediriger vers l'ancienne adresse.
NC_CONTENEUR=""; NC_DIR=""; NC_PROJET=""; NC_COMPOSE=""
nc_label() { docker inspect -f "{{ index .Config.Labels \"$1\" }}" "$NC_CONTENEUR" 2>/dev/null; }
nc_trouver() {
  NC_CONTENEUR=$(docker ps --format '{{.Names}} {{.Image}}' 2>/dev/null \
    | awk 'tolower($2) ~ /nextcloud/ && tolower($1) !~ /(cron|db|redis|proxy|notify|push)/ {print $1; exit}')
}
if command -v docker >/dev/null 2>&1; then
  nc_trouver
  if [ -n "$NC_CONTENEUR" ]; then
    NC_DIR=$(nc_label com.docker.compose.project.working_dir)
    NC_PROJET=$(nc_label com.docker.compose.project)
    NC_COMPOSE=$(nc_label com.docker.compose.project.config_files)
  fi
fi
NC_DIR="${NC_DIR_FORCE:-$NC_DIR}"
occ() { docker exec -u www-data "$NC_CONTENEUR" php occ "$@"; }
NC_CONF=(); NC_F_OPTS=()
for f in ${NC_COMPOSE//,/ }; do      # fichiers compose réellement utilisés par la pile
  [ -f "$f" ] && ! dans "$f" ${NC_CONF[@]+"${NC_CONF[@]}"} && { NC_CONF+=("$f"); NC_F_OPTS+=(-f "$f"); }
done
if [ -n "$NC_DIR" ] && [ -d "$NC_DIR" ]; then
  for f in "$NC_DIR"/docker-compose*.yml "$NC_DIR"/docker-compose*.yaml "$NC_DIR"/compose*.yml "$NC_DIR"/compose*.yaml "$NC_DIR"/.env "$NC_DIR"/*.env; do
    [ -f "$f" ] && ! dans "$f" ${NC_CONF[@]+"${NC_CONF[@]}"} && NC_CONF+=("$f")
  done
fi

# ---------- 3. Détection des anciens domaines et des anciennes adresses ----------
IPS_VM=$(hostname -I 2>/dev/null || true)
IP_VM=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit }}')
if [ -z "$IP_VM" ] || est_interne "$IP_VM"; then
  IP_VM=""
  for ip in $IPS_VM; do ip_valide "$ip" || continue; est_interne "$ip" || { IP_VM="$ip"; break; }; done
fi
est_ip_vm() { [[ " $IPS_VM $IP_VM " == *" $1 "* ]]; }

HOTES_TROUVES=(); IPS_TROUVEES=()
noter() {   # range une valeur lue dans la configuration parmi les domaines ou les adresses
  local h; h=$(hote_de "$1")
  [ -n "$h" ] || return 0
  if ip_valide "$h"; then
    est_interne "$h" && return 0
    dans "$h" ${IPS_TROUVEES[@]+"${IPS_TROUVEES[@]}"} || IPS_TROUVEES+=("$h")
  elif est_domaine "$h"; then
    dans "$h" ${HOTES_TROUVES[@]+"${HOTES_TROUVES[@]}"} || HOTES_TROUVES+=("$h")
  fi
  return 0
}
# a) Caddy : adresses du site qui sert Nextcloud et les applications (pas celles des autres sites)
if [ -f "$CADDYFILE" ]; then
  n=$(grep -nE 'fiche-client|localhost:8080|127\.0\.0\.1:8080' "$CADDYFILE" | head -1 | cut -d: -f1)
  if [ -n "$n" ]; then
    ligne=$(head -n "$n" "$CADDYFILE" | grep -E '^[^[:space:]#(].*\{[[:space:]]*$' | tail -1)
    ligne="${ligne%\{*}"
    for x in ${ligne//,/ }; do noter "$x"; done
  fi
fi
# b) pile Nextcloud : variables d'environnement qui portent le domaine
for f in ${NC_CONF[@]+"${NC_CONF[@]}"}; do
  while IFS= read -r v; do for x in ${v//,/ }; do noter "$x"; done
  done < <(grep -hoE '(OVERWRITEHOST|OVERWRITECLIURL|NEXTCLOUD_TRUSTED_DOMAINS)[[:space:]]*[=:][[:space:]]*[^#]*' "$f" 2>/dev/null \
             | sed -E 's/^[A-Z_]+[[:space:]]*[=:][[:space:]]*//' | tr -d "\"'" | tr -d '\r')
done
# c) applications : adresse de Nextcloud écrite dans leur configuration
if [ -d "$APPS_DIR" ]; then
  while IFS= read -r v; do noter "$v"; done < <(grep -rhE 'NEXTCLOUD_URL|NC_URL' "$APPS_DIR" \
      --include='docker-compose.yml' --include='.env' --include='app.py' --include='audit_client.py' 2>/dev/null \
      | grep -oE 'https?://[A-Za-z0-9.-]+' | sort -u)
fi
# d) réglages Nextcloud
if [ -n "$NC_CONTENEUR" ]; then
  while IFS= read -r v; do noter "$v"; done < <(occ config:system:get trusted_domains 2>/dev/null | tr -d '\r')
  noter "$(occ config:system:get overwritehost 2>/dev/null | tr -d '\r')"
  noter "$(occ config:system:get overwrite.cli.url 2>/dev/null | tr -d '\r')"
fi

ANCIENS_DEF=(); for h in ${HOTES_TROUVES[@]+"${HOTES_TROUVES[@]}"}; do [ "$h" == "$NOUVEAU_NOM" ] || ANCIENS_DEF+=("$h"); done
IPS_ANC_DEF=(); for ip in ${IPS_TROUVEES[@]+"${IPS_TROUVEES[@]}"}; do est_ip_vm "$ip" || IPS_ANC_DEF+=("$ip"); done

# ---------- 4. Questions (les valeurs détectées sont proposées : Entrée suffit) ----------
echo
if [ ${#ANCIENS_DEF[@]} -gt 0 ]; then info "Anciens domaines trouvés dans la configuration de cette VM : ${ANCIENS_DEF[*]}"
else info "Aucun ancien domaine trouvé dans la configuration de cette VM."; fi
ANCIENS=()
while true; do
  read -r -p "Anciens domaines à remplacer${ANCIENS_DEF[0]:+ [${ANCIENS_DEF[*]}]} (Entrée = ceux proposés ; ou tapez-les ; - = aucun) : " rep
  ANCIENS=(); mauvais=0
  if [ -z "$rep" ]; then ANCIENS=(${ANCIENS_DEF[@]+"${ANCIENS_DEF[@]}"}); break; fi
  non "$rep" && break
  for x in ${rep//,/ }; do
    h=$(hote_de "$x")
    if ! est_domaine "$h"; then erreur "« $x » n'est pas un nom de domaine."; mauvais=1
    elif [ "$h" != "$NOUVEAU_NOM" ]; then dans "$h" ${ANCIENS[@]+"${ANCIENS[@]}"} || ANCIENS+=("$h"); fi
  done
  [ $mauvais -eq 0 ] && break
done

echo
[ -n "$IP_VM" ] && info "Adresse réelle de cette VM : ${IP_VM}"
[ ${#IPS_ANC_DEF[@]} -gt 0 ] && info "Anciennes adresses trouvées dans la configuration : ${IPS_ANC_DEF[*]}"
ANCIENNES_IP=(); NOUVELLE_IP=""
while true; do
  read -r -p "Anciennes adresses IP à remplacer${IPS_ANC_DEF[0]:+ [${IPS_ANC_DEF[*]}]} (Entrée = celles proposées ; - = aucune) : " rep
  ANCIENNES_IP=(); mauvais=0
  if [ -z "$rep" ]; then ANCIENNES_IP=(${IPS_ANC_DEF[@]+"${IPS_ANC_DEF[@]}"}); break; fi
  non "$rep" && break
  for x in ${rep//,/ }; do
    if ! ip_valide "$x"; then erreur "« $x » n'est pas une adresse IP."; mauvais=1
    elif est_ip_vm "$x"; then alerte "${x} est l'adresse ACTUELLE de cette VM : elle n'est pas à remplacer, ignorée."
    else dans "$x" ${ANCIENNES_IP[@]+"${ANCIENNES_IP[@]}"} || ANCIENNES_IP+=("$x"); fi
  done
  [ $mauvais -eq 0 ] && break
done
if [ ${#ANCIENNES_IP[@]} -gt 0 ]; then
  while true; do
    read -r -p "Nouvelle adresse IP (celle de cette VM)${IP_VM:+ [$IP_VM]} : " rep
    rep="${rep// /}"; [ -z "$rep" ] && rep="$IP_VM"
    non "$rep" && { rep=""; break; }
    [ -z "$rep" ] && { erreur "Adresse de la VM inconnue : tapez-la, ou - pour ne pas changer d'adresse."; continue; }
    ip_valide "$rep" || { erreur "Adresse IP attendue, par exemple 192.168.5.105"; continue; }
    # garde-fous : en cas de refus, la question est reposée (Entrée = adresse réelle de la VM)
    if est_interne "$rep"; then
      alerte "${rep} est une adresse interne (Docker ou locale), pas l'adresse de la VM sur le réseau."
      read -r -p "L'utiliser quand même ? (oui/non) : " rep2; oui "$rep2" || continue
    elif [ -n "$IPS_VM" ] && ! est_ip_vm "$rep"; then
      alerte "${rep} n'est pas une adresse de cette VM (ses adresses : ${IPS_VM% })."
      read -r -p "L'utiliser quand même ? (oui/non) : " rep2; oui "$rep2" || continue
    fi
    break
  done
  NOUVELLE_IP="$rep"
  tmp=(); for ip in "${ANCIENNES_IP[@]}"; do [ "$ip" == "$NOUVELLE_IP" ] || tmp+=("$ip"); done   # jamais une adresse par elle-même
  ANCIENNES_IP=(${tmp[@]+"${tmp[@]}"})
  [ -z "$NOUVELLE_IP" ] && { ANCIENNES_IP=(); alerte "L'adresse IP ne sera pas changée."; }
fi

# ---------- 5. Règles de recherche et de remplacement ----------
# Un nom ou une adresse n'est remplacé que s'il est ENTIER : 192.168.5.10 ne touche pas
# 192.168.5.102, « avocat.x.tn » ne touche ni « monavocat.x.tn » ni l'adresse e-mail « a@x.tn ».
G_H='(^|[^A-Za-z0-9.@-])'; D_H='([^A-Za-z0-9-]|$)'
G_I='(^|[^0-9.])';         D_I='([^0-9]|$)'
N_URL_SED=$(printf '%s' "$NOUVELLE" | sed -e 's/[&|\\#]/\\&/g')
N_HOTE_SED=$(printf '%s' "$NOUVEL_HOTE" | sed -e 's/[&|\\#]/\\&/g')
N_HOTE_RE=$(echap "$NOUVEL_HOTE")

MOTIF=""; SED_OPTS=(); SED_CADDY=()
for h in ${ANCIENS[@]+"${ANCIENS[@]}"}; do
  r=$(echap "$h" | sed -e 's/\\\./\\\\*\\./g')      # accepte aussi les points échappés : avocat\.x\.tn
  MOTIF="${MOTIF:+$MOTIF|}${G_H}${r}${D_H}"
  # adresse complète d'abord (le protocole devient celui du nouveau domaine), puis le nom seul ;
  # deux passes pour deux noms séparés par un seul caractère
  SED_OPTS+=(-e "s#https?://${r}${D_H}#${N_URL_SED}\\1#g" -e "s#${G_H}${r}${D_H}#\\1${N_HOTE_SED}\\2#g" -e "s#${G_H}${r}${D_H}#\\1${N_HOTE_SED}\\2#g")
  # dans un Caddyfile le préfixe http:// ou https:// d'une adresse de site a un sens : on ne touche qu'au nom
  SED_CADDY+=(-e "s#(^|[^A-Za-z0-9.@-])${r}${D_H}#\\1${N_HOTE_SED}\\2#g" -e "s#(^|[^A-Za-z0-9.@-])${r}${D_H}#\\1${N_HOTE_SED}\\2#g")
done
# même nom mais autre protocole (http → https ou l'inverse) : partout sauf dans les Caddyfile
AUTRE_PROTO=$([ "$NOUVEAU_PROTO" == "https" ] && echo http || echo https)
MOTIF_PROTO="${AUTRE_PROTO}://${N_HOTE_RE}${D_H}"
SED_OPTS+=(-e "s#${AUTRE_PROTO}://${N_HOTE_RE}${D_H}#${N_URL_SED}\\1#g")
for ip in ${ANCIENNES_IP[@]+"${ANCIENNES_IP[@]}"}; do
  r=$(echap "$ip")
  MOTIF="${MOTIF:+$MOTIF|}${G_I}${r}${D_I}"
  SED_OPTS+=(-e "s#${G_I}${r}${D_I}#\\1${NOUVELLE_IP}\\2#g" -e "s#${G_I}${r}${D_I}#\\1${NOUVELLE_IP}\\2#g")
  SED_CADDY+=(-e "s#${G_I}${r}${D_I}#\\1${NOUVELLE_IP}\\2#g" -e "s#${G_I}${r}${D_I}#\\1${NOUVELLE_IP}\\2#g")
done
MOTIF_TOUT="${MOTIF:+$MOTIF|}${MOTIF_PROTO}"

echo
info "Nouveau domaine : ${NOUVELLE}"
[ ${#ANCIENS[@]} -gt 0 ] && info "Domaines remplacés : ${ANCIENS[*]}  →  ${NOUVEL_HOTE}"
[ ${#ANCIENNES_IP[@]} -gt 0 ] && info "Adresses remplacées : ${ANCIENNES_IP[*]}  →  ${NOUVELLE_IP}"

# ---------- 6. Recherche des fichiers ----------
est_caddyfile() { case "$1" in */Caddyfile*|Caddyfile*|*.caddy|*caddy-snippet*|/etc/caddy/*) return 0 ;; esac; return 1; }
concerne() {   # y a-t-il quelque chose à remplacer ? (dans un Caddyfile, le protocole seul ne compte pas)
  if est_caddyfile "$1"; then [ -n "$MOTIF" ] && grep -qE -- "$MOTIF" "$1" 2>/dev/null
  else grep -qE -- "$MOTIF_TOUT" "$1" 2>/dev/null; fi
}
compter() { if est_caddyfile "$1"; then grep -oE -- "$MOTIF" "$1" | wc -l; else grep -oE -- "$MOTIF_TOUT" "$1" | wc -l; fi; }
FICHIERS=()
for dossier in $DOSSIERS; do
  [ -e "$dossier" ] || { alerte "Dossier absent, ignoré : $dossier"; continue; }
  while IFS= read -r f; do
    [ "$f" -ef "$MOI" ] && continue
    concerne "$f" && FICHIERS+=("$f")
  done < <(grep "${GREP_OPTS[@]}" -- "$MOTIF_TOUT" "$dossier" 2>/dev/null)
done
NC_FICHIERS=()
for f in ${NC_CONF[@]+"${NC_CONF[@]}"}; do
  dans "$f" ${FICHIERS[@]+"${FICHIERS[@]}"} && continue
  if concerne "$f"; then FICHIERS+=("$f"); NC_FICHIERS+=("$f"); fi
done
CRON_A_CHANGER=0
if command -v crontab >/dev/null 2>&1 && crontab -l 2>/dev/null | grep -qE -- "$MOTIF_TOUT"; then CRON_A_CHANGER=1; fi

echo
if [ ${#FICHIERS[@]} -eq 0 ] && [ $CRON_A_CHANGER -eq 0 ]; then
  ok "Aucun fichier à modifier dans : $DOSSIERS${NC_DIR:+ $NC_DIR}"
else
  info "Fichiers concernés (nombre d'occurrences) :"
  for f in ${FICHIERS[@]+"${FICHIERS[@]}"}; do printf '   %3s × %s\n' "$(compter "$f")" "$f"; done
  [ $CRON_A_CHANGER -eq 1 ] && echo "     ↳ crontab de $(whoami)"
fi
[ -n "$NC_CONTENEUR" ] && info "Nextcloud : conteneur ${NC_CONTENEUR}${NC_DIR:+, pile $NC_DIR} — ses réglages seront mis à jour"
[ ${#NC_FICHIERS[@]} -gt 0 ] && alerte "La pile Docker de Nextcloud contient d'anciennes valeurs : elle sera corrigée, puis Nextcloud sera recréé (coupure d'environ une minute)."

if [ "$SIMULATION" = "1" ]; then echo; ok "SIMULATION : rien n'a été modifié."; exit 0; fi
if [ ${#FICHIERS[@]} -eq 0 ] && [ $CRON_A_CHANGER -eq 0 ] && [ -z "$NC_CONTENEUR" ] && ! command -v caddy >/dev/null 2>&1; then exit 0; fi

echo
read -r -p "Appliquer ces changements ? (oui/non) : " rep
oui "$rep" || { alerte "Annulé, rien n'a été modifié."; exit 0; }

# ---------- 7. Sauvegarde et remplacement ----------
HORO=$(date +%F_%H%M%S)
mkdir -p "$SAUVEGARDE_DIR"
ARCHIVE="$SAUVEGARDE_DIR/avant-domaine-$HORO.tar.gz"
if [ ${#FICHIERS[@]} -gt 0 ]; then
  tar czf "$ARCHIVE" -P "${FICHIERS[@]}" 2>/dev/null && ok "Sauvegarde : $ARCHIVE  (restaurer : tar xzf $ARCHIVE -P)"
fi
printf '%s\n' "$NOUVELLE" > "$MEMOIRE" 2>/dev/null || true

APPS_MODIFIEES=(); CADDY_MODIFIE=0
for f in ${FICHIERS[@]+"${FICHIERS[@]}"}; do
  if est_caddyfile "$f"; then sed -i -E "${SED_CADDY[@]}" "$f"; else sed -i -E "${SED_OPTS[@]}" "$f"; fi
  ok "modifié : $f"
  case "$f" in
    "$APPS_DIR"/*) app="${f#"$APPS_DIR"/}"; app="${app%%/*}"
                   [ -f "$APPS_DIR/$app/docker-compose.yml" ] && ! dans "$app" ${APPS_MODIFIEES[@]+"${APPS_MODIFIEES[@]}"} && APPS_MODIFIEES+=("$app") ;;
  esac
  [ "$f" == "$CADDYFILE" ] && CADDY_MODIFIE=1
done
if [ $CRON_A_CHANGER -eq 1 ]; then
  crontab -l > "$SAUVEGARDE_DIR/crontab-$HORO.txt"
  crontab -l | sed -E "${SED_OPTS[@]}" | crontab -
  ok "crontab mise à jour (ancienne copie : $SAUVEGARDE_DIR/crontab-$HORO.txt)"
fi

# ---------- 8. Nextcloud : pile Docker, puis réglages ----------
NC_RECREE=1
if [ ${#NC_FICHIERS[@]} -gt 0 ] && command -v docker >/dev/null 2>&1; then
  info "Recréation de Nextcloud avec le nouveau domaine…"
  NC_CMD=(docker compose); [ -n "$NC_PROJET" ] && [ ${#NC_F_OPTS[@]} -gt 0 ] && NC_CMD+=(-p "$NC_PROJET" "${NC_F_OPTS[@]}")
  if (cd "$NC_DIR" && "${NC_CMD[@]}" up -d); then
    ok "Nextcloud recréé"
    for i in $(seq 1 40); do nc_trouver; [ -n "$NC_CONTENEUR" ] && occ status >/dev/null 2>&1 && break; sleep 3; done
  else
    NC_RECREE=0
    erreur "Nextcloud : échec de la recréation — à relancer : cd $NC_DIR && docker compose up -d"
  fi
fi
if [ -n "$NC_CONTENEUR" ]; then
  mapfile -t ACTUELS < <(occ config:system:get trusted_domains 2>/dev/null | tr -d '\r')
  if occ status >/dev/null 2>&1; then
    # domaines de confiance : nouveau domaine + adresse de la VM, sans les anciens ni les adresses internes
    IP_CONFIANCE="${NOUVELLE_IP:-$IP_VM}"
    VOULUS=("$NOUVEAU_NOM"); [ -n "$IP_CONFIANCE" ] && VOULUS+=("$IP_CONFIANCE")
    for x in ${ACTUELS[@]+"${ACTUELS[@]}"}; do
      [ -n "$x" ] || continue
      dans "$x" "${VOULUS[@]}" && continue
      dans "$x" ${ANCIENS[@]+"${ANCIENS[@]}"} && continue
      dans "$x" ${ANCIENNES_IP[@]+"${ANCIENNES_IP[@]}"} && continue
      ip_valide "$x" && est_interne "$x" && continue
      VOULUS+=("$x")
    done
    if [ "${ACTUELS[*]-}" == "${VOULUS[*]}" ]; then
      ok "Nextcloud : domaines de confiance déjà corrects (${VOULUS[*]})"
    else
      i=0; echec=0
      for x in "${VOULUS[@]}"; do occ config:system:set trusted_domains "$i" --value="$x" >/dev/null || echec=1; i=$((i + 1)); done
      for ((j = ${#ACTUELS[@]} + 5; j >= i; j--)); do occ config:system:delete trusted_domains "$j" >/dev/null 2>&1; done
      [ $echec -eq 0 ] && ok "Nextcloud : domaines de confiance = ${VOULUS[*]}" || erreur "Nextcloud : domaines de confiance non mis à jour (occ config:system:set trusted_domains …)"
    fi
    occ config:system:set overwrite.cli.url --value="$NOUVELLE" >/dev/null && ok "Nextcloud : overwrite.cli.url = ${NOUVELLE}"
    if [ -n "$(occ config:system:get overwritehost 2>/dev/null)" ]; then
      occ config:system:set overwritehost --value="$NOUVEL_HOTE" >/dev/null && ok "Nextcloud : overwritehost = ${NOUVEL_HOTE}"
    fi
    if [ -n "$(occ config:system:get overwriteprotocol 2>/dev/null)" ]; then
      occ config:system:set overwriteprotocol --value="$NOUVEAU_PROTO" >/dev/null && ok "Nextcloud : overwriteprotocol = ${NOUVEAU_PROTO}"
    fi
  else
    alerte "Nextcloud : impossible d'exécuter occ dans ${NC_CONTENEUR} — vérifiez trusted_domains à la main."
  fi
fi

# ---------- 9. Caddy ----------
caddy_recharger() {
  command -v caddy >/dev/null 2>&1 || return 1
  if caddy validate --config "$CADDYFILE" --adapter caddyfile >/dev/null 2>&1; then
    systemctl reload caddy 2>/dev/null || caddy reload --config "$CADDYFILE" --adapter caddyfile
    ok "Caddy rechargé"
  else
    erreur "Le Caddyfile ne passe pas la validation : Caddy n'a PAS été rechargé."
    erreur "Vérifiez avec : caddy validate --config $CADDYFILE --adapter caddyfile   (sauvegarde : $ARCHIVE)"
    return 1
  fi
}
[ $CADDY_MODIFIE -eq 1 ] && caddy_recharger

# Boucle de redirections : un autre proxy, placé devant la VM, lui parle en HTTP simple ;
# Caddy répond « passez en HTTPS », le proxy renvoie en HTTP, et ainsi de suite.
boucle_detectee() {
  command -v curl >/dev/null 2>&1 || return 1
  local r code loc
  r=$(curl -sk -o /dev/null -m 10 -w '%{http_code} %{redirect_url}' "${NOUVELLE}/" 2>/dev/null) || return 1
  code="${r%% *}"; loc="${r#* }"
  [[ "$code" =~ ^30[1278]$ ]] && [ "${loc%/}" == "${NOUVELLE%/}" ]
}
# Fait accepter le HTTP simple au site du nouveau domaine :  hôte, IP {  →  http://hôte, https://hôte, https://IP {
caddy_accepter_http() {
  [ -f "$CADDYFILE" ] || return 1
  grep -qE "^([^[:space:]#].*)?http://${N_HOTE_RE}([ ,:{]|\$)" "$CADDYFILE" && { ok "Caddy accepte déjà le HTTP pour ${NOUVEL_HOTE}"; return 0; }
  local n; n=$(grep -nE "^([^[:space:]#(].*[ ,/])?${N_HOTE_RE}([ ,:{]|\$).*\{[[:space:]]*\$" "$CADDYFILE" | head -1 | cut -d: -f1)
  [ -n "$n" ] || { alerte "Ligne du site ${NOUVEL_HOTE} introuvable dans $CADDYFILE"; return 1; }
  # hôte (avec ou sans préfixe, même en double) → « http://hôte, https://hôte » une seule fois ; les autres adresses → https://
  awk -v L="$n" -v H="$NOUVEL_HOTE" 'NR==L {
        sub(/[[:space:]]*\{[[:space:]]*$/, ""); k = split($0, a, /,[[:space:]]*/); out = ""; fait = 0;
        for (i = 1; i <= k; i++) { x = a[i]; gsub(/^[[:space:]]+|[[:space:]]+$/, "", x); if (x == "") continue;
          nu = x; sub(/^https?:\/\//, "", nu);
          if (nu == H) { if (fait) continue; r = "http://" H ", https://" H; fait = 1 }
          else if (x ~ /^https?:\/\//) r = x; else r = "https://" x;
          if (vu[r]++) continue;
          out = out (out == "" ? "" : ", ") r }
        print out " {"; next } { print }' "$CADDYFILE" > "$CADDYFILE.nouveau"
  if caddy validate --config "$CADDYFILE.nouveau" --adapter caddyfile >/dev/null 2>&1; then
    cp "$CADDYFILE" "$SAUVEGARDE_DIR/Caddyfile-$HORO.avant-http"
    mv "$CADDYFILE.nouveau" "$CADDYFILE"
    ok "Caddy : le site accepte maintenant le HTTP du proxy frontal → $(sed -n "${n}p" "$CADDYFILE")"
    caddy_recharger
  else
    rm -f "$CADDYFILE.nouveau"
    erreur "La modification du Caddyfile n'est pas valide : rien n'a été changé."
    return 1
  fi
}
if command -v caddy >/dev/null 2>&1 && [ -f "$CADDYFILE" ]; then
  sleep 2
  if boucle_detectee; then
    echo
    alerte "Boucle de redirections détectée sur ${NOUVELLE} : un autre proxy, devant cette VM, lui parle en HTTP."
    read -r -p "Corriger en faisant accepter le HTTP à Caddy pour ${NOUVEL_HOTE} ? (oui/non) : " rep
    if oui "$rep"; then
      caddy_accepter_http && sleep 2 && { boucle_detectee && alerte "La boucle persiste : vérifiez le proxy frontal." || ok "Plus de boucle de redirections."; }
    fi
  fi
fi

# ---------- 10. Reconstruction des applications modifiées ----------
APPS_EN_ATTENTE=0
if [ ${#APPS_MODIFIEES[@]} -gt 0 ] && command -v docker >/dev/null 2>&1; then
  echo
  info "Applications à reconstruire : ${APPS_MODIFIEES[*]}"
  read -r -p "Reconstruire maintenant ? (oui/non) : " rep
  if oui "$rep"; then
    docker network inspect dokploy-network >/dev/null 2>&1 || docker network create dokploy-network >/dev/null
    for app in "${APPS_MODIFIEES[@]}"; do
      echo -e "${BLEU}=== $app ===${FIN}"
      (cd "$APPS_DIR/$app" && docker compose up -d --build --force-recreate) && ok "$app redémarrée" || { erreur "$app : échec (voir docker logs)"; APPS_EN_ATTENTE=1; }
    done
  else
    APPS_EN_ATTENTE=1
  fi
fi

# ---------- 11. Vérification finale ----------
echo
echo -e "${BLEU}═══════════ Vérification ═══════════${FIN}"
PROBLEMES=0
# a) plus aucune ancienne valeur dans les fichiers
if [ -n "$MOTIF" ]; then
  RESTE=()
  for dossier in $DOSSIERS; do
    [ -e "$dossier" ] || continue
    while IFS= read -r f; do [ "$f" -ef "$MOI" ] || RESTE+=("$f"); done < <(grep "${GREP_OPTS[@]}" -- "$MOTIF" "$dossier" 2>/dev/null)
  done
  for f in ${NC_CONF[@]+"${NC_CONF[@]}"}; do grep -qE -- "$MOTIF" "$f" 2>/dev/null && RESTE+=("$f"); done
  if [ ${#RESTE[@]} -eq 0 ]; then ok "Plus aucun ancien domaine ni ancienne adresse dans les fichiers"
  else PROBLEMES=1; alerte "Anciennes valeurs encore présentes dans : ${RESTE[*]}"; fi
fi
# a bis) valeurs détectées au départ mais que vous avez choisi de ne pas remplacer
LAISSES=()
for x in ${ANCIENS_DEF[@]+"${ANCIENS_DEF[@]}"}; do dans "$x" ${ANCIENS[@]+"${ANCIENS[@]}"} || LAISSES+=("$x"); done
for x in ${IPS_ANC_DEF[@]+"${IPS_ANC_DEF[@]}"}; do dans "$x" ${ANCIENNES_IP[@]+"${ANCIENNES_IP[@]}"} || LAISSES+=("$x"); done
[ ${#LAISSES[@]} -gt 0 ] && { PROBLEMES=1; alerte "Non remplacés à votre demande, encore dans la configuration : ${LAISSES[*]}"; }
# b) Caddy connaît bien le nouveau domaine
if [ -f "$CADDYFILE" ]; then
  if grep -qE "^([^[:space:]#(].*[ ,/])?${N_HOTE_RE}([ ,:{]|\$)" "$CADDYFILE"; then ok "Caddy : site ${NOUVEL_HOTE} présent → $(grep -E "^([^[:space:]#(].*[ ,/])?${N_HOTE_RE}([ ,:{]|\$)" "$CADDYFILE" | head -1)"
  else PROBLEMES=1; alerte "Caddy : aucun site pour ${NOUVEL_HOTE} dans ${CADDYFILE} — ajoutez-le sur la ligne du site."; fi
fi
# c) le conteneur Nextcloud a bien reçu le nouveau nom
if [ -n "$NC_CONTENEUR" ]; then
  v=$(docker exec "$NC_CONTENEUR" printenv OVERWRITEHOST 2>/dev/null | tr -d '\r' || true)
  if [ -n "$v" ] && [ "$v" != "$NOUVEL_HOTE" ]; then
    PROBLEMES=1
    alerte "Le conteneur Nextcloud a encore OVERWRITEHOST=${v} : corrigez ${NC_DIR:-sa pile Docker}, puis  cd ${NC_DIR:-…} && docker compose up -d"
  elif [ $NC_RECREE -eq 0 ]; then PROBLEMES=1; alerte "Nextcloud n'a pas pu être recréé :  cd $NC_DIR && docker compose up -d"
  else ok "Nextcloud : adresse principale ${NOUVEL_HOTE}"; fi
  dc=$(occ config:system:get trusted_domains 2>/dev/null | tr -d '\r' | tr '\n' ' ')
  [ -n "$dc" ] && info "Nextcloud : domaines de confiance → ${dc% }"
fi
# d) applications
[ $APPS_EN_ATTENTE -eq 1 ] && { PROBLEMES=1; alerte "Applications modifiées mais pas reconstruites : ${APPS_MODIFIEES[*]} —  docker compose up -d --build  dans chaque dossier."; }
# e) le site répond, et renvoie bien vers le nouveau domaine
if command -v curl >/dev/null 2>&1; then
  r=$(curl -sk -o /dev/null -m 10 -w '%{http_code} %{redirect_url}' "${NOUVELLE}/" 2>/dev/null); [ -n "$r" ] || r="000 "
  code="${r%% *}"; loc="${r#* }"
  case "$code" in
    200|401|403) ok "Test ${NOUVELLE}/ : réponse ${code}" ;;
    30[12378])
      if [ "${loc%/}" == "${NOUVELLE%/}" ]; then PROBLEMES=1; alerte "Test ${NOUVELLE}/ : réponse ${code} vers elle-même — boucle de redirections (proxy frontal en HTTP)."
      elif [ "$(hote_de "$loc")" == "$NOUVEAU_NOM" ]; then ok "Test ${NOUVELLE}/ : réponse ${code} vers ${loc}"
      else PROBLEMES=1; alerte "Test ${NOUVELLE}/ : redirection ${code} vers ${loc:-?} — ce n'est pas le nouveau domaine."; fi ;;
    000) PROBLEMES=1; alerte "Test ${NOUVELLE}/ : aucune réponse — le DNS de ${NOUVEAU_NOM} doit pointer vers cette VM (ou vers son proxy)." ;;
    *)   PROBLEMES=1; alerte "Test ${NOUVELLE}/ : réponse ${code} — à vérifier." ;;
  esac
fi
echo
if [ $PROBLEMES -eq 0 ]; then ok "Terminé : cette VM répond sur ${NOUVELLE}"
else
  alerte "Terminé, avec des points à corriger (lignes ⚠ ci-dessus)."
  [ -f "$ARCHIVE" ] && info "Sauvegarde des fichiers d'avant : $ARCHIVE"
fi
