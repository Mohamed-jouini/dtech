#!/bin/bash
# =============================================================================
#  changer_domaine.sh — adapte une VM à son nouveau domaine ET à sa nouvelle adresse IP.
#  Remplace l'ancien domaine et l'ancienne adresse IP par les nouveaux, partout :
#    • toutes les applications (code, docker-compose.yml, .env, gabarits, scripts)
#    • la configuration de la VM : Caddy, tableau de bord /srv/dashboard, crontab
#    • Nextcloud (trusted_domains, overwrite.cli.url, overwritehost, overwriteprotocol)
#  puis recharge Caddy, détecte une éventuelle boucle de redirections (VM derrière
#  un autre proxy) et propose de la corriger, et reconstruit les applications modifiées.
#
#  Usage (en root, sur la VM) :   bash changer_domaine.sh
#  Le script DEMANDE :
#    1. l'ancien et le nouveau domaine, avec http:// ou https://
#    2. l'ancienne et la nouvelle adresse IP (Entrée pour ne pas changer d'adresse)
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
CADDYFILE="${CADDYFILE:-/etc/caddy/Caddyfile}"
SIMULATION="${SIMULATION:-0}"
SAUVEGARDE_DIR="${SAUVEGARDE_DIR:-/root/sauvegardes-domaine}"
EXCLURE_DIRS=(.git __pycache__ node_modules venv .venv uploads)
EXCLURE_FICHIERS=('*.db' '*.db-wal' '*.db-shm' '*.sqlite' '*.tgz' '*.tar' '*.tar.gz' '*.zip' '*.png' '*.jpg' '*.jpeg' '*.pdf' '*.ico' '*.pyc' '*.bak' '*.bak*' '*.ancien' '*.old' '*.orig' '*.avant-*' '*.log')

ROUGE='\033[0;31m'; VERT='\033[0;32m'; JAUNE='\033[1;33m'; BLEU='\033[0;34m'; FIN='\033[0m'
info()  { echo -e "${BLEU}➜${FIN} $*"; }
ok()    { echo -e "${VERT}✔${FIN} $*"; }
alerte(){ echo -e "${JAUNE}⚠${FIN} $*"; }
erreur(){ echo -e "${ROUGE}✘${FIN} $*" >&2; }
oui()   { [[ "$1" =~ ^(o|oui|y|yes)$ ]]; }

# ---------- 1. Saisie et contrôle ----------
lire_url() {   # $1 = invite ; renvoie une URL http(s)://hôte sans « / » final
  local url
  while true; do
    read -r -p "$1" url
    url="${url%/}"; url="${url// /}"
    if [[ "$url" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]]; then echo "$url"; return; fi
    erreur "Format attendu : http://exemple.tn ou https://exemple.tn (sans chemin)"
  done
}
ip_valide() {
  [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  local i; for i in 1 2 3 4; do [ "${BASH_REMATCH[$i]}" -le 255 ] || return 1; done
}
lire_ip() {    # $1 = invite, $2 = valeur proposée (facultative) ; Entrée seule = valeur proposée ou vide
  local ip
  while true; do
    read -r -p "$1" ip
    ip="${ip// /}"
    [ -z "$ip" ] && { echo "${2:-}"; return; }
    [[ "$ip" =~ ^(-|non|n|no)$ ]] && { echo ""; return; }     # « - » : ne pas changer d'adresse
    if ip_valide "$ip"; then echo "$ip"; return; fi
    erreur "Adresse IP attendue, par exemple 192.168.5.104 (ou Entrée pour ignorer)"
  done
}

echo -e "${BLEU}═══════════ Changement de domaine et d'adresse IP ═══════════${FIN}"
ANCIENNE=$(lire_url "Ancien domaine (avec http:// ou https://) : ")
NOUVELLE=$(lire_url "Nouveau domaine (avec http:// ou https://) : ")
ANCIEN_HOTE="${ANCIENNE#*://}"
NOUVEL_HOTE="${NOUVELLE#*://}"
CHANGER_DOMAINE=1
[ "$ANCIENNE" == "$NOUVELLE" ] && CHANGER_DOMAINE=0

# Adresses IP : on propose celles qu'on peut deviner
IPS_VM=$(hostname -I 2>/dev/null || true)
IP_VM_DEF=$(echo "$IPS_VM" | awk '{print $1}')
IP_ANC_DEF=""
if [ -f "$CADDYFILE" ]; then   # une IP écrite dans le Caddyfile qui n'est pas celle de cette VM = ancienne adresse
  for ip in $(grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' "$CADDYFILE" | sort -u); do
    case " $IPS_VM 127.0.0.1 0.0.0.0 " in *" $ip "*) ;; *) IP_ANC_DEF="$ip"; break ;; esac
  done
fi
echo
info "Adresse IP : Entrée = valeur entre crochets (ou rien s'il n'y en a pas) ; tapez - pour ne pas changer d'adresse."
ANCIENNE_IP=$(lire_ip "Ancienne adresse IP de la VM${IP_ANC_DEF:+ [$IP_ANC_DEF]} : " "$IP_ANC_DEF")
NOUVELLE_IP=""
CHANGER_IP=0
if [ -n "$ANCIENNE_IP" ]; then
  NOUVELLE_IP=$(lire_ip "Nouvelle adresse IP de la VM${IP_VM_DEF:+ [$IP_VM_DEF]} : " "$IP_VM_DEF")
  if [ -z "$NOUVELLE_IP" ]; then alerte "Pas de nouvelle adresse : l'adresse IP ne sera pas changée."
  elif [ "$ANCIENNE_IP" == "$NOUVELLE_IP" ]; then alerte "Adresses identiques : l'adresse IP ne sera pas changée."
  else CHANGER_IP=1; fi
fi

if [ $CHANGER_DOMAINE -eq 0 ] && [ $CHANGER_IP -eq 0 ]; then
  erreur "Rien à changer : même domaine et pas de nouvelle adresse IP."; exit 1
fi

# Échappements pour grep -E / sed -E
echap() { printf '%s' "$1" | sed -e 's/[.[\*^$/&|()+?{}]/\\&/g'; }
A_HOTE_RE=$(echap "$ANCIEN_HOTE")
N_URL_SED=$(printf '%s' "$NOUVELLE" | sed -e 's/[&|\\#]/\\&/g')
N_HOTE_SED=$(printf '%s' "$NOUVEL_HOTE" | sed -e 's/[&|\\#]/\\&/g')
A_IP_RE=$(echap "$ANCIENNE_IP")
# une IP n'est remplacée que si elle est entière : 192.168.5.10 ne doit pas toucher 192.168.5.102
IP_BORNEE="(^|[^0-9.])${A_IP_RE}([^0-9]|\$)"

MOTIF=""
[ $CHANGER_DOMAINE -eq 1 ] && MOTIF="$A_HOTE_RE"
[ $CHANGER_IP -eq 1 ] && MOTIF="${MOTIF:+$MOTIF|}$IP_BORNEE"

echo
if [ $CHANGER_DOMAINE -eq 1 ]; then
  info "Domaine : ${ANCIENNE} → ${NOUVELLE}"
  info "   règle : http(s)://${ANCIEN_HOTE} → ${NOUVELLE}, puis ${ANCIEN_HOTE} seul → ${NOUVEL_HOTE}"
else
  info "Domaine inchangé : ${NOUVELLE}"
fi
[ $CHANGER_IP -eq 1 ] && info "Adresse IP : ${ANCIENNE_IP} → ${NOUVELLE_IP}"

# ---------- 2. Recherche ----------
GREP_OPTS=(-rIlE)
for d in "${EXCLURE_DIRS[@]}"; do GREP_OPTS+=(--exclude-dir="$d"); done
for f in "${EXCLURE_FICHIERS[@]}"; do GREP_OPTS+=(--exclude="$f"); done

# Nextcloud (conteneur Docker) et dossier de sa pile docker compose.
# L'image Nextcloud lit OVERWRITEHOST, OVERWRITECLIURL, NEXTCLOUD_TRUSTED_DOMAINS… dans
# son docker-compose.yml / .env : ces variables PRIMENT sur les réglages faits par occ.
# Si l'ancien domaine y reste, Nextcloud continue de rediriger vers l'ancienne adresse.
NC_CONTENEUR=""; NC_DIR=""
if command -v docker >/dev/null 2>&1; then
  NC_CONTENEUR=$(docker ps --format '{{.Names}} {{.Image}}' 2>/dev/null \
    | awk 'tolower($2) ~ /nextcloud/ && tolower($1) !~ /(cron|db|redis|proxy|notify|push)/ {print $1; exit}')
  [ -n "$NC_CONTENEUR" ] && NC_DIR=$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.project.working_dir" }}' "$NC_CONTENEUR" 2>/dev/null)
fi
NC_DIR="${NC_DIR_FORCE:-$NC_DIR}"

FICHIERS=()
for dossier in $DOSSIERS; do
  [ -e "$dossier" ] || { alerte "Dossier absent, ignoré : $dossier"; continue; }
  while IFS= read -r f; do FICHIERS+=("$f"); done < <(grep "${GREP_OPTS[@]}" -- "$MOTIF" "$dossier" 2>/dev/null)
done
NC_FICHIERS=()
if [ -n "$NC_DIR" ] && [ -d "$NC_DIR" ]; then
  for f in "$NC_DIR"/docker-compose*.yml "$NC_DIR"/docker-compose*.yaml "$NC_DIR"/compose*.yml "$NC_DIR"/compose*.yaml "$NC_DIR"/.env "$NC_DIR"/*.env; do
    [ -f "$f" ] || continue
    case " ${FICHIERS[*]} " in *" $f "*) continue ;; esac
    if grep -qE -- "$MOTIF" "$f" 2>/dev/null; then FICHIERS+=("$f"); NC_FICHIERS+=("$f"); fi
  done
fi

CRON_A_CHANGER=0
if command -v crontab >/dev/null 2>&1 && crontab -l 2>/dev/null | grep -qE -- "$MOTIF"; then CRON_A_CHANGER=1; fi

echo
if [ ${#FICHIERS[@]} -eq 0 ] && [ $CRON_A_CHANGER -eq 0 ]; then
  ok "Aucune occurrence trouvée dans : $DOSSIERS"
else
  info "Fichiers concernés (nombre d'occurrences) :"
  for f in "${FICHIERS[@]}"; do
    printf '   %3s × %s\n' "$(grep -oE -- "$MOTIF" "$f" | wc -l)" "$f"
  done
  [ $CRON_A_CHANGER -eq 1 ] && echo "     ↳ crontab de $(whoami)"
fi

[ -n "$NC_CONTENEUR" ] && info "Conteneur Nextcloud détecté : ${NC_CONTENEUR}${NC_DIR:+ (pile : $NC_DIR)} — domaines de confiance et adresse principale seront mis à jour"
[ ${#NC_FICHIERS[@]} -gt 0 ] && alerte "La configuration de la pile Nextcloud contient l'ancienne valeur : elle sera corrigée, puis Nextcloud devra être recréé."

if [ "$SIMULATION" = "1" ]; then echo; ok "SIMULATION : rien n'a été modifié."; exit 0; fi
if [ ${#FICHIERS[@]} -eq 0 ] && [ $CRON_A_CHANGER -eq 0 ] && [ -z "$NC_CONTENEUR" ]; then exit 0; fi

echo
read -r -p "Appliquer ces changements ? (oui/non) : " rep
oui "$rep" || { alerte "Annulé, rien n'a été modifié."; exit 0; }

# ---------- 3. Sauvegarde ----------
HORO=$(date +%F_%H%M%S)
mkdir -p "$SAUVEGARDE_DIR"
ARCHIVE="$SAUVEGARDE_DIR/avant-domaine-$HORO.tar.gz"
if [ ${#FICHIERS[@]} -gt 0 ]; then
  tar czf "$ARCHIVE" -P "${FICHIERS[@]}" 2>/dev/null && ok "Sauvegarde : $ARCHIVE  (restaurer : tar xzf $ARCHIVE -P)"
fi

# ---------- 4. Remplacement ----------
SED_OPTS=()
if [ $CHANGER_DOMAINE -eq 1 ]; then
  SED_OPTS+=(-e "s#https?://${A_HOTE_RE}#${N_URL_SED}#g" -e "s#${A_HOTE_RE}#${N_HOTE_SED}#g")
fi
if [ $CHANGER_IP -eq 1 ]; then   # deux passes : deux adresses collées par un seul séparateur
  SED_OPTS+=(-e "s#${IP_BORNEE}#\\1${NOUVELLE_IP}\\2#g" -e "s#${IP_BORNEE}#\\1${NOUVELLE_IP}\\2#g")
fi

APPS_MODIFIEES=()
CADDY_MODIFIE=0
for f in "${FICHIERS[@]}"; do
  sed -i -E "${SED_OPTS[@]}" "$f"
  ok "modifié : $f"
  case "$f" in
    "$APPS_DIR"/*) app="${f#"$APPS_DIR"/}"; app="${app%%/*}"
                   [ -f "$APPS_DIR/$app/docker-compose.yml" ] && [[ ! " ${APPS_MODIFIEES[*]} " =~ " $app " ]] && APPS_MODIFIEES+=("$app") ;;
  esac
  [ "$f" == "$CADDYFILE" ] && CADDY_MODIFIE=1
done

if [ $CRON_A_CHANGER -eq 1 ]; then
  crontab -l > "$SAUVEGARDE_DIR/crontab-$HORO.txt"
  crontab -l | sed -E "${SED_OPTS[@]}" | crontab -
  ok "crontab mise à jour (ancienne copie : $SAUVEGARDE_DIR/crontab-$HORO.txt)"
fi

# ---------- 5. Nextcloud ----------
if [ -n "$NC_CONTENEUR" ]; then
  occ() { docker exec -u www-data "$NC_CONTENEUR" php occ "$@"; }
  nc_confiance() {   # ajoute $1 aux domaines de confiance s'il n'y est pas
    if occ config:system:get trusted_domains | grep -qxF -- "$1"; then
      ok "Nextcloud : $1 déjà dans trusted_domains"
    else
      local n; n=$(occ config:system:get trusted_domains | wc -l)
      occ config:system:set trusted_domains "$n" --value="$1" >/dev/null && ok "Nextcloud : $1 ajouté à trusted_domains"
    fi
  }
  if occ config:system:get trusted_domains >/dev/null 2>&1; then
    nc_confiance "$NOUVEL_HOTE"
    [ $CHANGER_IP -eq 1 ] && nc_confiance "$NOUVELLE_IP"
    if [ $CHANGER_DOMAINE -eq 1 ]; then
      occ config:system:set overwrite.cli.url --value="$NOUVELLE" >/dev/null && ok "Nextcloud : overwrite.cli.url = ${NOUVELLE}"
      if occ config:system:get overwritehost >/dev/null 2>&1; then
        occ config:system:set overwritehost --value="$NOUVEL_HOTE" >/dev/null && ok "Nextcloud : overwritehost = ${NOUVEL_HOTE}"
      fi
      proto="${NOUVELLE%%://*}"
      if occ config:system:get overwriteprotocol >/dev/null 2>&1; then
        occ config:system:set overwriteprotocol --value="$proto" >/dev/null && ok "Nextcloud : overwriteprotocol = ${proto}"
      fi
    fi
  else
    alerte "Nextcloud : impossible d'exécuter occ dans ${NC_CONTENEUR} — mettez trusted_domains à jour à la main."
  fi
fi

# ---------- 6. Caddy ----------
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
  awk -v L="$n" -v H="$NOUVEL_HOTE" 'NR==L {
        sub(/[[:space:]]*\{[[:space:]]*$/, ""); k = split($0, a, /,[[:space:]]*/); out = "";
        for (i = 1; i <= k; i++) { x = a[i]; gsub(/^[[:space:]]+|[[:space:]]+$/, "", x);
          if (x ~ /^https?:\/\//) r = x; else if (x == H) r = "http://" x ", https://" x; else r = "https://" x;
          out = out (i > 1 ? ", " : "") r }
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
N_HOTE_RE=$(echap "$NOUVEL_HOTE")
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

# ---------- 6 bis. Pile Nextcloud : ses variables d'environnement ont changé ----------
if [ ${#NC_FICHIERS[@]} -gt 0 ] && command -v docker >/dev/null 2>&1; then
  echo
  info "La configuration de Nextcloud a changé : ${NC_FICHIERS[*]}"
  read -r -p "Recréer les conteneurs Nextcloud maintenant (coupure d'environ une minute) ? (oui/non) : " rep
  if oui "$rep"; then
    (cd "$NC_DIR" && docker compose up -d) && ok "Nextcloud recréé avec le nouveau domaine" || erreur "Nextcloud : échec de la recréation (cd $NC_DIR && docker compose up -d)"
  else
    alerte "Tant que Nextcloud n'est pas recréé, il peut rediriger vers l'ancienne adresse :  cd $NC_DIR && docker compose up -d"
  fi
fi

# ---------- 7. Reconstruction des applications modifiées ----------
if [ ${#APPS_MODIFIEES[@]} -gt 0 ] && command -v docker >/dev/null 2>&1; then
  echo
  info "Applications à reconstruire : ${APPS_MODIFIEES[*]}"
  read -r -p "Reconstruire maintenant ? (oui/non) : " rep
  if oui "$rep"; then
    docker network inspect dokploy-network >/dev/null 2>&1 || docker network create dokploy-network >/dev/null
    for app in "${APPS_MODIFIEES[@]}"; do
      echo -e "${BLEU}=== $app ===${FIN}"
      (cd "$APPS_DIR/$app" && docker compose up -d --build --force-recreate) && ok "$app redémarrée" || erreur "$app : échec (voir docker logs)"
    done
  else
    alerte "Pensez à lancer : docker compose up -d --build dans chaque dossier modifié."
  fi
fi

# ---------- 8. Bilan ----------
echo
[ $CHANGER_DOMAINE -eq 1 ] && ok "Domaine : ${ANCIENNE}  →  ${NOUVELLE}"
[ $CHANGER_IP -eq 1 ] && ok "Adresse IP : ${ANCIENNE_IP}  →  ${NOUVELLE_IP}"
if command -v curl >/dev/null 2>&1; then
  code=$(curl -sk -o /dev/null -m 10 -w '%{http_code}' "${NOUVELLE}/" 2>/dev/null); [ -n "$code" ] || code=000
  case "$code" in
    200|302|303|401|403) ok "Test ${NOUVELLE}/ : réponse ${code}" ;;
    000) alerte "Test ${NOUVELLE}/ : aucune réponse — le DNS de ${NOUVEL_HOTE} doit pointer vers cette VM." ;;
    *)   alerte "Test ${NOUVELLE}/ : réponse ${code} — à vérifier." ;;
  esac
fi
