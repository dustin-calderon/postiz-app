#!/bin/bash
# Prueba desplegar.sh entero sin tocar nada real: un git de verdad en un
# directorio temporal y un `docker` de mentira que guarda en ficheros qué imagen
# corre y si está sana. Las copias de build.sh, alertar.sh y volcar-app.sh
# también son de mentira. Corre en Linux (el sed de desplegar.sh es el de GNU).
#
#   bash docs/architecture/scripts/test_desplegar.sh

set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/desplegar.sh"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fallos=0

# ── el docker de mentira ──
mkdir -p "$T/bin" "$T/estado"
cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
E="$ESTADO"
tag() { sed -n 's|^postiz-custom:||p' "$E/imagen"; }
case "$*" in
  "inspect -f {{.Config.Image}} postiz") cat "$E/imagen" ;;
  "inspect -f {{.Config.Hostname}} postiz") echo "c-$(tag)" ;;
  "inspect -f {{.State.Health.Status}} postiz")
    grep -qx "$(tag)" "$E/rotas" 2>/dev/null && echo unhealthy || echo healthy ;;
  "exec postiz pm2 jlist") echo '[]' ;;
  "exec -i postiz node -e "*) cat > /dev/null; echo ok ;;
  "exec postiz node -e "*) echo 307 ;;
  "exec temporal temporal task-queue describe "*)
    echo "  UNVERSIONED  workflow  1@c-$(tag)  now  100000" ;;
  # Una imagen en «viejas» no arrancó su missing-post: el que ve Temporal es el
  # de antes del arranque, con sus actividades terminadas. Una en «paradas» lo
  # arrancó pero nunca llegó a terminar una actividad. Las dos escuchan la cola.
  "exec temporal temporal workflow show -w missing-post-workflow "*)
    ini=$(date -u +%Y-%m-%dT%H:%M:%S.123456789Z) act=EVENT_TYPE_ACTIVITY_TASK_COMPLETED
    grep -qx "$(tag)" "$E/viejas" 2>/dev/null && ini=2020-01-01T00:00:00.000Z
    grep -qx "$(tag)" "$E/paradas" 2>/dev/null && act=EVENT_TYPE_ACTIVITY_TASK_SCHEDULED
    printf '{"events":[{"eventTime":"%s","eventType":"EVENT_TYPE_WORKFLOW_EXECUTION_STARTED"},{"eventTime":"%s","eventType":"%s"}]}\n' \
      "$ini" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$act" ;;
  "compose -f "*" up -d --no-deps postiz")
    sed -n 's|^[[:space:]]*image: ||p' "$3" > "$E/imagen"; echo "up $(cat "$E/imagen")" >> "$E/ups" ;;
  *) echo "docker de mentira: no sé hacer «$*»" >&2; exit 99 ;;
esac
EOF
chmod +x "$T/bin/docker"

# ── build.sh, verifica-arranque, alertar y volcar de mentira ──
mkdir -p "$T/postiz" "$T/ops/backup" "$T/volcados"
cat > "$T/postiz/build.sh" <<'EOF'
[ -e "$ESTADO/build-falla" ] && exit 1
sha=$(git -C "$DESPLEGAR_REPO" rev-parse --short HEAD)
sed -i -E "s|^([[:space:]]*image: postiz-custom:)[^[:space:]]+|\1local-$sha|" "$DESPLEGAR_DIR/docker-compose.yml"
EOF
echo 'echo verifica' > "$T/postiz/verifica-arranque.sh"
# Como el de verdad: el mensaje por stdin con --stdin, y si no, por argv.
cat > "$T/ops/alertar.sh" <<'EOF'
#!/bin/bash
if [ "$1" = --stdin ]; then shift; texto=$(cat); else texto=$2; fi
printf '== %s SIN_AGENTE=%s\n%s\n' "$1" "${SIN_AGENTE:-0}" "$texto" >> "$ESTADO/avisos"
EOF
printf '#!/bin/bash\necho volcado-de-$1\n' > "$T/ops/backup/volcar-app.sh"
chmod +x "$T/ops/alertar.sh" "$T/ops/backup/volcar-app.sh"

# ── el repo: un origen y el clon que despliega ──
git init -q --bare "$T/origen.git"
git clone -q "$T/origen.git" "$T/trabajo" 2>/dev/null
g() { git -C "$T/trabajo" -c user.email=t@t -c user.name=t "$@"; }
g checkout -q -b custom/postiz-dc
mkdir -p "$T/trabajo/apps" "$T/trabajo/docs/architecture/scripts"
# Las copias versionadas, iguales a las vivas de mentira: un despliegue compara
# unas con otras.
cp "$T/postiz/build.sh" "$T/postiz/verifica-arranque.sh" "$T/trabajo/docs/architecture/scripts/"
cp "$SCRIPT" "$T/postiz/desplegar.sh"; cp "$SCRIPT" "$T/trabajo/docs/architecture/scripts/"
# El compose versionado: igual al vivo salvo la etiqueta, que no cuenta.
printf 'services:\n  postiz:\n    image: postiz-custom:local-cualquiera\n' > "$T/trabajo/docs/architecture/scripts/docker-compose.yml"
commit() { echo "$RANDOM" > "$T/trabajo/$1"; g add -A; g commit -qm "$2"; g push -q origin custom/postiz-dc; g rev-parse --short HEAD; }
BASE=$(commit apps/a.ts "código base")
git clone -q -b custom/postiz-dc "$T/origen.git" "$T/repo"

export PATH="$T/bin:$PATH" ESTADO="$T/estado" DESPLEGAR_REPO="$T/repo" \
  DESPLEGAR_DIR="$T/postiz" DESPLEGAR_SCRIPTS="$T/scripts" DESPLEGAR_OPS="$T/ops" DESPLEGAR_VOLCADOS="$T/volcados" \
  DESPLEGAR_ESPERA_MAX=2 DESPLEGAR_PAUSA=0

corriendo() { echo "postiz-custom:local-$1" > "$T/estado/imagen"
  printf 'services:\n  postiz:\n    image: postiz-custom:local-%s\n' "$1" > "$T/postiz/docker-compose.yml"
  rm -f "$T/estado/avisos" "$T/estado/ups" "$T/estado/rotas" "$T/estado/viejas" "$T/estado/paradas" "$T/estado/build-falla" "$T/postiz/.desplegar-fallido"; }
es() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "MAL  $1: esperaba «$3», hay «$2»"; fallos=$((fallos+1)); fi; }
aviso() { cat "$T/estado/avisos" 2>/dev/null; }

echo "-- 1. Lo que corre es lo último: nada que hacer"
corriendo "$BASE"
bash "$SCRIPT" --si-hay-cambios
es "sin despliegue" "$(cat "$T/estado/ups" 2>/dev/null)" ""
es "sin aviso" "$(aviso)" ""

echo "-- 2. Solo cambió documentación: nada que hacer"
commit docs/x.md "docs" > /dev/null
bash "$SCRIPT" --si-hay-cambios
es "sin despliegue" "$(cat "$T/estado/ups" 2>/dev/null)" ""

echo "-- 3. Cambió código y queda sano: se despliega"
NUEVO=$(commit apps/b.ts "arreglo")
mkdir -p "$T/volcados"; echo viejo > "$T/volcados/postiz-2020-01-01-0000.dump"; echo ajeno > "$T/volcados/n8n-2020-01-01-0000.dump"
bash "$SCRIPT" --si-hay-cambios
es "de postiz queda solo el volcado de este despliegue" "$(ls "$T/volcados" | grep -c '^postiz-')" "1"
es "y el de otra app no se toca" "$(cat "$T/volcados/n8n-2020-01-01-0000.dump")" "ajeno"; rm "$T/volcados/n8n-2020-01-01-0000.dump"
es "corre la nueva" "$(cat "$T/estado/imagen")" "postiz-custom:local-$NUEVO"
es "un despliegue bueno no avisa a nadie" "$(aviso)" ""
es "volcado antes" "$(cat "$T/volcados"/*.dump)" "volcado-de-postiz"
es "el clon avanzó" "$(git -C "$T/repo" rev-parse --short HEAD)" "$NUEVO"

echo "-- 4. La imagen nueva no queda sana: vuelve sola a la anterior"
corriendo "$BASE"; echo "local-$NUEVO" > "$T/estado/rotas"
bash "$SCRIPT" --si-hay-cambios; rc=$?
es "sale con error" "$rc" "1"
es "vuelve a correr la anterior" "$(cat "$T/estado/imagen")" "postiz-custom:local-$BASE"
es "compose en la anterior" "$(sed -n 's|^ *image: ||p' "$T/postiz/docker-compose.yml")" "postiz-custom:local-$BASE"
es "avisa al bus" "$(aviso | head -2)" "== postiz-despliegue SIN_AGENTE=0
🔴 Postiz: el despliegue de $NUEVO falló"
aviso | grep -q "se volvió a local-$BASE, que está sano" && echo "ok   dice que la vuelta atrás está sana" || { echo "MAL  no dice que la vuelta atrás está sana"; fallos=$((fallos+1)); }

echo "-- 5. Si ni la vuelta atrás queda sana, lo dice"
corriendo "$BASE"; printf 'local-%s\n' "$NUEVO" "$BASE" > "$T/estado/rotas"
bash "$SCRIPT" --si-hay-cambios
aviso | grep -q "TAMPOCO. Postiz está caído" && echo "ok   avisa de que Postiz está caído" || { echo "MAL  no avisa de la caída"; fallos=$((fallos+1)); }

echo "-- 6. El build falla: no se toca el contenedor"
corriendo "$BASE"; touch "$T/estado/build-falla"
bash "$SCRIPT" --si-hay-cambios; rc=$?
es "sale con error" "$rc" "1"
es "sin despliegue" "$(cat "$T/estado/ups" 2>/dev/null)" ""
aviso | grep -q "build.sh falló" && echo "ok   avisa del build" || { echo "MAL  no avisa del build"; fallos=$((fallos+1)); }

echo "-- 7. Un commit que ya falló no se vuelve a intentar en la pasada siguiente"
corriendo "$BASE"; echo "local-$NUEVO" > "$T/estado/rotas"
bash "$SCRIPT" --si-hay-cambios > /dev/null
rm -f "$T/estado/avisos" "$T/estado/ups"
bash "$SCRIPT" --si-hay-cambios; rc=$?
es "no vuelve a desplegar" "$(cat "$T/estado/ups" 2>/dev/null)" ""
es "no vuelve a avisar" "$(aviso)" ""
es "sale bien" "$rc" "0"

echo "-- 8. Un commit nuevo sí se intenta"
OTRO=$(commit apps/c.ts "arreglo del arreglo")
bash "$SCRIPT" --si-hay-cambios > /dev/null
es "despliega el nuevo" "$(cat "$T/estado/imagen")" "postiz-custom:local-$OTRO"

echo "-- 9. A mano, el commit que falló se reintenta"
corriendo "$BASE"; echo "$OTRO" > "$T/postiz/.desplegar-fallido"
bash "$SCRIPT" > /dev/null
es "lo despliega" "$(cat "$T/estado/imagen")" "postiz-custom:local-$OTRO"
es "y olvida el fallo" "$(cat "$T/postiz/.desplegar-fallido" 2>/dev/null)" ""

echo "-- 10. Una copia viva distinta de la del repo abre incidencia"
corriendo "$BASE"; echo "# editada a mano" >> "$T/postiz/build.sh"
bash "$SCRIPT" > /dev/null
es "encola la deriva" "$(aviso | head -1)" "== postiz-copias SIN_AGENTE=0"
aviso | grep -q "build.sh" && echo "ok   nombra la copia" || { echo "MAL  no nombra la copia"; fallos=$((fallos+1)); }

echo "-- 11. Del compose solo cuenta lo que no es la etiqueta de la imagen"
cp "$T/trabajo/docs/architecture/scripts/build.sh" "$T/postiz/build.sh"   # lo que dejó la 10
corriendo "$BASE"
bash "$SCRIPT" > /dev/null
es "la etiqueta distinta no es deriva" "$(aviso)" ""
corriendo "$BASE"; echo "    restart: always" >> "$T/postiz/docker-compose.yml"
bash "$SCRIPT" > /dev/null
aviso | grep -q "docker-compose.yml" && echo "ok   un cambio de verdad en el compose sí lo es" || { echo "MAL  no ve el cambio del compose"; fallos=$((fallos+1)); }

# Las dos condiciones de «Temporal ejecuta» se prueban por separado: quitar
# cualquiera de las dos de desplegar.sh tiene que romper uno de estos casos.
temporal_no_ejecuta() {
  corriendo "$BASE"; echo "local-$OTRO" > "$T/estado/$1"
  bash "$SCRIPT" > /dev/null; rc=$?
  es "sale con error" "$rc" "1"
  es "vuelve a correr la anterior" "$(cat "$T/estado/imagen")" "postiz-custom:local-$BASE"
  aviso | grep -q "se volvió a local-$BASE, que está sano" && echo "ok   la anterior, que sí ejecuta, cuenta como sana" || { echo "MAL  no da por sana la anterior"; fallos=$((fallos+1)); }
}

echo "-- 12. Temporal enseña la ejecución de antes del arranque, con actividades: vuelve a la anterior"
temporal_no_ejecuta viejas

echo "-- 13. El missing-post es de este arranque pero ninguna actividad termina: vuelve a la anterior"
temporal_no_ejecuta paradas
echo "-- 14. Un script del cron que cambia solo en la rama: sin despliegue, pero se ve"
# Lo que pasó con el cerrojo del archivo (29-11-2026): el arreglo fusionado
# no tocaba la imagen, y la copia vieja siguió corriendo.
mkdir -p "$T/scripts"; echo "version vieja" > "$T/scripts/postiz-archivo-drive.py"
SOLO=$(commit docs/architecture/scripts/postiz-archivo-drive.py "arreglo del archivo")
corriendo "$SOLO"
bash "$SCRIPT" --si-hay-cambios > /dev/null
es "sin despliegue" "$(cat "$T/estado/ups" 2>/dev/null)" ""
es "encola la deriva" "$(aviso | head -1)" "== postiz-copias SIN_AGENTE=0"
aviso | grep -q "$T/scripts/postiz-archivo-drive.py" && echo "ok   nombra la copia con su ruta" || { echo "MAL  no nombra la copia"; fallos=$((fallos+1)); }
git -C "$T/repo" show "origin/custom/postiz-dc:docs/architecture/scripts/postiz-archivo-drive.py" > "$T/scripts/postiz-archivo-drive.py"
corriendo "$SOLO"
bash "$SCRIPT" --si-hay-cambios > /dev/null
es "copiada, deja de serlo" "$(aviso)" ""
echo
[ "$fallos" -eq 0 ] && echo "TODO BIEN" || { echo "$fallos FALLOS"; exit 1; }
