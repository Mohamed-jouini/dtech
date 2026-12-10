#!/bin/bash
# =============================================================================
#  cabinettheme.sh — gère le thème du tableau de bord Nextcloud (app « cabinettheme »)
#
#  Usage (en root, sur la VM) :
#     bash cabinettheme.sh installer    # copie le dossier dans Nextcloud puis active
#     bash cabinettheme.sh activer      # démarre  (occ app:enable)
#     bash cabinettheme.sh desactiver   # arrête   (occ app:disable)
#     bash cabinettheme.sh etat         # activé ou non, version installée
#
#  Le conteneur Nextcloud est détecté automatiquement ; pour l'imposer :
#     NC=nom-du-conteneur bash cabinettheme.sh installer
# =============================================================================
set -u
APP=cabinettheme
ICI="$(cd "$(dirname "$0")" && pwd)"
SOURCE="${SOURCE:-$ICI/$APP}"

ROUGE='\033[0;31m'; VERT='\033[0;32m'; BLEU='\033[0;34m'; FIN='\033[0m'
ok()     { echo -e "${VERT}✔${FIN} $*"; }
info()   { echo -e "${BLEU}➜${FIN} $*"; }
erreur() { echo -e "${ROUGE}✘${FIN} $*" >&2; }

# ---------- conteneur Nextcloud ----------
NC="${NC:-$(docker ps --format '{{.Names}} {{.Image}}' 2>/dev/null \
      | awk 'tolower($2) ~ /nextcloud/ && tolower($1) !~ /(cron|db|redis|proxy|notify|push)/ {print $1; exit}')}"
[ -n "$NC" ] || { erreur "Conteneur Nextcloud introuvable. Indiquez-le : NC=nom bash $0 $*"; exit 1; }
occ() { docker exec -u www-data "$NC" php occ "$@"; }

case "${1:-}" in
  installer)
    [ -f "$SOURCE/appinfo/info.xml" ] || { erreur "Dossier du thème introuvable : $SOURCE"; exit 1; }
    DEST=$(docker exec "$NC" sh -c 'for d in /var/www/html/custom_apps /var/www/html/apps; do [ -d "$d" ] && echo "$d" && break; done')
    [ -n "$DEST" ] || { erreur "Dossier custom_apps introuvable dans $NC"; exit 1; }
    info "Conteneur : $NC — destination : $DEST/$APP"
    docker exec "$NC" rm -rf "$DEST/$APP.nouveau"
    docker cp "$SOURCE" "$NC:$DEST/$APP.nouveau" || { erreur "Copie impossible"; exit 1; }
    docker exec "$NC" sh -c "rm -rf '$DEST/$APP' && mv '$DEST/$APP.nouveau' '$DEST/$APP' && chown -R www-data:www-data '$DEST/$APP'"
    ok "Fichiers copiés"
    occ app:enable "$APP" && ok "Thème activé — rechargez le tableau de bord avec Ctrl+F5"
    ;;
  activer|start|enable)
    occ app:enable "$APP" && ok "Thème activé"
    ;;
  desactiver|stop|disable)
    occ app:disable "$APP" && ok "Thème désactivé (le tableau de bord Nextcloud d'origine revient)"
    ;;
  etat|status)
    if occ app:list --output=json 2>/dev/null | grep -q "\"enabled\":{[^}]*\"$APP\""; then
      ok "$APP est ACTIVÉ (version $(occ app:getpath $APP >/dev/null 2>&1 && occ config:app:get $APP installed_version 2>/dev/null))"
    else
      info "$APP est désactivé ou non installé"
    fi
    ;;
  *)
    echo "Usage : bash $0 {installer|activer|desactiver|etat}"
    exit 1
    ;;
esac
