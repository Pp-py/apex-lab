#!/usr/bin/env bash
#
# test-doctor.sh — Self-test de doctor.sh contra fixtures rotas a propósito.
#
# Un chequeo que devuelve [OK] porque su grep está mal escrito es peor que no
# tenerlo: da confianza falsa. Acá cada chequeo se ejercita en su caso sano Y
# en el roto, y se verifica el código de salida.
#
# Sin dependencias: bash y coreutils. Corre en CI junto al shellcheck.
#
# Uso:  ./scripts/test-doctor.sh
# Sale: 0 si pasan todos, 1 si falla alguno.
#
set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly REPO

# shellcheck source=scripts/lib/checks.sh
source "${REPO}/scripts/lib/checks.sh"
# shellcheck source=scripts/lib/checks-env.sh
source "${REPO}/scripts/lib/checks-env.sh"
# ports-free vive en la lib de runtime (mira sockets y Docker), pero su
# decision se prueba igual que el resto: con sondas falsas.
# shellcheck source=scripts/lib/checks-runtime.sh
source "${REPO}/scripts/lib/checks-runtime.sh"
# Las constantes derivadas que check_env_drift necesita.
# shellcheck source=versions.env
source "${REPO}/versions.env"
# shellcheck source=scripts/base-profile.sh
source "${REPO}/scripts/base-profile.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

N_PASS=0; N_FAIL=0
if [[ -t 1 ]]; then C_G=$'\033[0;32m'; C_R=$'\033[0;31m'; C_0=$'\033[0m'
else C_G=""; C_R=""; C_0=""; fi

# esperado <rc> <id> <descripcion> -- <funcion> [args...]
esperado() {
  local want="$1" id="$2" desc="$3"; shift 4   # el 4o es el '--'
  local got=0
  CHECK_DETAIL=""; CHECK_FIX=""
  "$@" || got=$?
  if [[ "${got}" -eq "${want}" ]]; then
    N_PASS=$((N_PASS+1))
    printf '  %sok%s    %-24s %s\n' "${C_G}" "${C_0}" "${id}" "${desc}"
  else
    N_FAIL=$((N_FAIL+1))
    printf '  %sFALLO%s %-24s %s  (esperaba rc=%s, dio rc=%s)\n' \
      "${C_R}" "${C_0}" "${id}" "${desc}" "${want}" "${got}"
    printf '        detalle: %s\n' "${CHECK_DETAIL%%$'\n'*}"
    [[ -z "${CHECK_FIX}" ]] || printf '        arreglo: %s\n' "${CHECK_FIX}"
  fi
}

# contiene <texto> <id> <desc> — verifica el MENSAJE, no solo el codigo.
contiene() {
  local aguja="$1" id="$2" desc="$3"
  if [[ "${CHECK_DETAIL}${CHECK_FIX}" == *"${aguja}"* ]]; then
    N_PASS=$((N_PASS+1)); printf '  %sok%s    %-24s %s\n' "${C_G}" "${C_0}" "${id}" "${desc}"
  else
    N_FAIL=$((N_FAIL+1))
    printf '  %sFALLO%s %-24s %s  (no menciona "%s")\n' "${C_R}" "${C_0}" "${id}" "${desc}" "${aguja}"
  fi
}

env_con() { printf '%s\n' "$@" > "${TMP}/env"; printf '%s' "${TMP}/env"; }

printf '\nChequeos estaticos (0=OK 1=FAIL 2=WARN 3=SKIP)\n\n'

# --- init-exec-bit -------------------------------------------------------
mkdir -p "${TMP}/init_ok" && : > "${TMP}/init_ok/01.sh" && chmod +x "${TMP}/init_ok/01.sh"
mkdir -p "${TMP}/init_nox" && : > "${TMP}/init_nox/01.sh" && chmod -x "${TMP}/init_nox/01.sh"
esperado 0 init-exec-bit "acepta .sh con +x"           -- check_init_exec_bit "${TMP}/init_ok"
esperado 1 init-exec-bit "detecta .sh SIN +x"          -- check_init_exec_bit "${TMP}/init_nox"
esperado 3 init-exec-bit "sin init/ es SKIP, no FAIL"  -- check_init_exec_bit "${TMP}/no_existe"

# --- init-inert-example --------------------------------------------------
mkdir -p "${TMP}/init_ej" && : > "${TMP}/init_ej/01_workspace.sh.example"
mkdir -p "${TMP}/init_otro" && : > "${TMP}/init_otro/notas.txt" && : > "${TMP}/init_otro/01.sh"
mkdir -p "${TMP}/init_doc" && : > "${TMP}/init_doc/01.sh" && : > "${TMP}/init_doc/README.md"
esperado 1 init-inert-example "detecta el .sh.example colgado" -- check_init_inert "${TMP}/init_ej"
esperado 2 init-inert-example "avisa de otras extensiones"     -- check_init_inert "${TMP}/init_otro"
esperado 0 init-inert-example "el README.md no molesta"        -- check_init_inert "${TMP}/init_doc"

# --- prereqs: Compose v2 -------------------------------------------------
#
# Tener `docker` no implica tener el plugin de Compose v2, y todo el repo usa
# `docker compose`. Sin este caso, el chequeo pasaba en verde y el usuario
# fallaba recien en el `up`.
# shellcheck disable=SC2317  # dobles de prueba: los invoca el chequeo
hay_compose()  { return 0; }
# shellcheck disable=SC2317
falta_compose() { return 1; }

COMPOSE_PROBE=hay_compose \
  esperado 0 prereqs "con Compose v2 presente"   -- check_required_commands
COMPOSE_PROBE=falta_compose \
  esperado 1 prereqs "sin el plugin de Compose"  -- check_required_commands
contiene 'docker-compose'  prereqs "aclara que el binario suelto no alcanza"
contiene 'plugin'          prereqs "manda a instalar el plugin"

# --- image-tag-conflict / project-collision ------------------------------
#
# Dos clones del repo en el mismo host se pisan en silencio: el tag de la
# imagen y el COMPOSE_PROJECT_NAME son globales al demonio de Docker. Lo que se
# prueba acá es la decision, con el lector de labels de compose reemplazado.
# Los dobles llevan el `shellcheck disable` uno por uno: los invoca el
# chequeo, no este archivo, y shellcheck no puede ver esa llamada indirecta.
# Van los dos codigos porque shellcheck lo renombro: hasta 0.10 avisa SC2317 y
# desde 0.11 SC2329. CI usa el del runner; tu maquina puede tener el otro.
# `_compose` y `_compose_workdir_de` se redefinen en el lugar —sin delegar en
# otra funcion— porque una indirección acá le parece codigo muerto a shellcheck.
# shellcheck disable=SC2317,SC2329
_compose() { printf 'apexlab-db\n'; }

# Con el tag inexistente no hay nada que chequear.
esperado 0 image-tag "un tag que no existe esta libre" \
  -- check_image_tag_conflict "apex-lab-inexistente:0" "${REPO}"

# shellcheck disable=SC2317,SC2329
_compose_workdir_de() { printf '/home/otro/apex-lab'; }
SCRIPT_DIR="${REPO}" RT_PROJECT="apexlab" ENV_FILE="${TMP}/env" \
  esperado 1 project-collision "contenedores de otro clon: FAIL" -- check_project_collision
contiene 'OTRO'        project-collision "dice que son de otro directorio"
contiene '/home/otro'  project-collision "nombra el directorio ajeno"
contiene 'down -v'     project-collision "advierte que un down -v borra lo ajeno"

# shellcheck disable=SC2317,SC2329
_compose_workdir_de() { printf '%s' "${REPO}"; }
SCRIPT_DIR="${REPO}" RT_PROJECT="apexlab" ENV_FILE="${TMP}/env" \
  esperado 0 project-collision "contenedores propios: OK" -- check_project_collision

# shellcheck disable=SC2317,SC2329
_compose_workdir_de() { printf ''; }
SCRIPT_DIR="${REPO}" RT_PROJECT="apexlab" ENV_FILE="${TMP}/env" \
  esperado 0 project-collision "algo que no es de compose no cuenta" -- check_project_collision

unset -f _compose _compose_workdir_de

# --- ports-free ----------------------------------------------------------
#
# Las sondas reales abren sockets y consultan Docker; acá se reemplazan por
# falsas para poder ejercitar la decision en los cuatro casos. El bug que
# motivo este chequeo fue un `up` que murio con "port is already allocated"
# sin decir que puerto cambiar.
libre()     { return 1; }          # nada escucha
ocupado()   { return 0; }          # todo escucha
nuestro()   { return 0; }          # ...y es de este proyecto
ajeno()     { return 1; }          # ...y es de otro
PORTS_ENV="$(env_con 'DB_PORT=1521' 'ORDS_PORT=8080' 'MAILPIT_PORT=8025' 'COMPOSE_PROJECT_NAME=apexlab')"

PORT_PROBE=libre PORT_OWNER_IS_US=ajeno \
  esperado 0 ports-free "puertos libres"                     -- check_ports_free "${PORTS_ENV}"
PORT_PROBE=ocupado PORT_OWNER_IS_US=ajeno \
  esperado 1 ports-free "ocupados por otro: FAIL"            -- check_ports_free "${PORTS_ENV}"
PORT_PROBE=ocupado PORT_OWNER_IS_US=nuestro \
  esperado 0 ports-free "ocupados por nosotros: el stack ya esta arriba" -- check_ports_free "${PORTS_ENV}"
esperado 3 ports-free "sin .env es SKIP, no FAIL"            -- check_ports_free "${TMP}/no_existe"

PORT_PROBE=ocupado PORT_OWNER_IS_US=ajeno check_ports_free "${PORTS_ENV}" || true
for aguja in 1521 8080 8025 'already allocated' 'DB_PORT='; do
  if [[ "${CHECK_DETAIL}${CHECK_FIX}" == *"${aguja}"* ]]; then
    N_PASS=$((N_PASS+1)); printf '  %sok%s    %-24s %s\n' "${C_G}" "${C_0}" "ports-free" "el mensaje nombra ${aguja}"
  else
    N_FAIL=$((N_FAIL+1)); printf '  %sFALLO%s %-24s %s\n' "${C_R}" "${C_0}" "ports-free" "el mensaje NO nombra ${aguja}"
  fi
done

# --- bind-addr -----------------------------------------------------------
esperado 2 bind-addr "detecta 0.0.0.0"          -- check_bind_addr "$(env_con 'BIND_ADDR=0.0.0.0')"
esperado 0 bind-addr "acepta loopback"          -- check_bind_addr "$(env_con 'BIND_ADDR=127.0.0.1')"
esperado 0 bind-addr "ausente = default seguro" -- check_bind_addr "$(env_con 'OTRA=1')"
esperado 3 bind-addr "sin .env es SKIP"         -- check_bind_addr "${TMP}/no_existe_env"

# --- compose-shm ---------------------------------------------------------
printf 'services:\n  db:\n    image: x\n'                  > "${TMP}/c_sin.yml"
printf 'services:\n  db:\n    shm_size: 1gb\n'             > "${TMP}/c_1gb.yml"
printf 'services:\n  db:\n    shm_size: 2gb\n'             > "${TMP}/c_2gb.yml"
esperado 1 compose-shm "detecta shm_size ausente" -- check_compose_shm "${TMP}/c_sin.yml"
esperado 1 compose-shm "detecta shm_size < 2gb"   -- check_compose_shm "${TMP}/c_1gb.yml"
esperado 0 compose-shm "acepta 2gb"               -- check_compose_shm "${TMP}/c_2gb.yml"

# --- seed-dir-mount ------------------------------------------------------
esperado 1 seed-dir-mount "detecta initdb.d (nunca corre)" \
  -- check_seed_dir_mount "$(env_con 'DB_SEED_DIR=/container-entrypoint-initdb.d')"
esperado 0 seed-dir-mount "acepta startdb.d" \
  -- check_seed_dir_mount "$(env_con 'DB_SEED_DIR=/container-entrypoint-startdb.d')"

# --- app-password-charset ------------------------------------------------
esperado 1 app-password "detecta espacio"   -- check_app_passwords "$(env_con 'APP_PASSWORD=a b' 'PDBADMIN_PASSWORD=ok')"
esperado 1 app-password "detecta comilla"   -- check_app_passwords "$(env_con 'APP_PASSWORD=ok' 'PDBADMIN_PASSWORD=a"b')"
esperado 1 app-password "detecta backslash" -- check_app_passwords "$(env_con 'APP_PASSWORD=a\b' 'PDBADMIN_PASSWORD=ok')"
# El '&' rompe SQL*Plus en el build pero NO el DDL de las semillas: la regla es
# distinta a proposito, y confundirlas seria reportar un FAIL que no existe.
esperado 0 app-password "acepta & (regla de semilla, no de build)" \
  -- check_app_passwords "$(env_con 'APP_PASSWORD=a&b' 'PDBADMIN_PASSWORD=Ok_2026#')"

# --- init-seed-vars ------------------------------------------------------
esperado 1 init-seed-vars "detecta una variable faltante" \
  -- check_seed_vars "$(env_con 'APP_WORKSPACE=D' 'APP_SCHEMA=D' 'APP_WS_USER=D' 'APP_EMAIL=d@d' 'APP_PASSWORD=d')"
esperado 0 init-seed-vars "acepta las seis" \
  -- check_seed_vars "$(env_con 'APP_WORKSPACE=D' 'APP_SCHEMA=D' 'APP_WS_USER=D' 'APP_EMAIL=d@d' 'APP_PASSWORD=d' 'PDBADMIN_PASSWORD=d')"

# --- ords-static-mount (bug A) -------------------------------------------
mkdir -p "${TMP}/proy_vacio/cache/apex"
mkdir -p "${TMP}/proy_ok/cache/apex/$(dirname "${ORDS_STATIC_PROBE}")"
: > "${TMP}/proy_ok/cache/apex/${ORDS_STATIC_PROBE}"
esperado 1 ords-static-mount "detecta cache/apex vacio (bug A)" -- check_ords_static_mount "${TMP}/proy_vacio" proyecto
esperado 1 ords-static-mount "detecta cache/apex ausente"       -- check_ords_static_mount "${TMP}/no_existe" proyecto
# En el repo, ./cache lo genera build.sh: su ausencia es SKIP, no FAIL. Sin esta
# distincion, un `git clone` recien hecho daria rojo y el chequeo seria ruido.
esperado 3 ords-static-mount "sin ./cache en el repo es SKIP"   -- check_ords_static_mount "${TMP}/no_existe" repo
esperado 0 ords-static-mount "acepta los estaticos presentes"   -- check_ords_static_mount "${TMP}/proy_ok" repo

# --- sql-ascii -----------------------------------------------------------
mkdir -p "${TMP}/repo_ascii/sql" "${TMP}/repo_acento/sql"
printf -- '-- comentario sano\nSELECT 1 FROM dual;\n'      > "${TMP}/repo_ascii/sql/10.sql"
printf -- '-- comentario con accion\nSELECT 1 FROM dual;\n' > "${TMP}/repo_acento/sql/10.sql"
printf -- '-- una e\xc3\xb1e colada\n'                     >> "${TMP}/repo_acento/sql/10.sql"
esperado 0 sql-ascii "acepta SQL 100% ASCII"   -- check_sql_ascii "${TMP}/repo_ascii"
esperado 1 sql-ascii "detecta una enie en .sql" -- check_sql_ascii "${TMP}/repo_acento"
esperado 3 sql-ascii "sin sql/ es SKIP"         -- check_sql_ascii "${TMP}/no_existe"

# y el caso dificil: el acento escondido en un heredoc de install-apex.sh
mkdir -p "${TMP}/repo_here/sql" "${TMP}/repo_here/scripts"
printf 'SELECT 1 FROM dual;\n' > "${TMP}/repo_here/sql/10.sql"
printf 'log "fuera del heredoc: ac\xc3\xa1 los acentos SI valen"\n' >  "${TMP}/repo_here/scripts/install-apex.sh"
printf 'sqlplus <<SQL\nPROMPT operaci\xc3\xb3n\nSQL\n'              >> "${TMP}/repo_here/scripts/install-apex.sh"
esperado 1 sql-ascii "detecta un acento DENTRO del heredoc" -- check_sql_ascii "${TMP}/repo_here"

# --- init-example-integrity ---------------------------------------------
mkdir -p "${TMP}/ej_ok" && : > "${TMP}/ej_ok/01.sh.example" && chmod +x "${TMP}/ej_ok/01.sh.example"
mkdir -p "${TMP}/ej_nox" && : > "${TMP}/ej_nox/01.sh.example" && chmod -x "${TMP}/ej_nox/01.sh.example"
esperado 0 init-example "acepta plantillas con +x"  -- check_init_example_integrity "${TMP}/ej_ok"
esperado 1 init-example "detecta plantilla sin +x"  -- check_init_example_integrity "${TMP}/ej_nox"

# --- git-exec-bit --------------------------------------------------------
# Se reproduce el escenario exacto que rompio el CI de este repo: core.fileMode
# en false, un chmod +x posterior al `git add`, y el indice quedandose en 644.
GR="${TMP}/gitrepo"
mkdir -p "${GR}" && git init -q "${GR}" && git -C "${GR}" config core.fileMode false
printf '#!/bin/sh\n' > "${GR}/run.sh"
git -C "${GR}" add run.sh              # entra a 100644: todavia no es ejecutable
chmod +x "${GR}/run.sh"                # el disco cambia, el indice no se entera
esperado 1 git-exec-bit "detecta +x en disco y 644 en el indice" -- check_git_exec_bit "${GR}"

git -C "${GR}" update-index --chmod=+x run.sh
esperado 0 git-exec-bit "acepta cuando el indice coincide"       -- check_git_exec_bit "${GR}"

chmod -x "${GR}/run.sh"                # ahora al reves: 755 en el indice, 644 en disco
esperado 2 git-exec-bit "avisa del caso inverso"                 -- check_git_exec_bit "${GR}"
esperado 3 git-exec-bit "fuera de un repo git es SKIP"           -- check_git_exec_bit "${TMP}/init_ok"

# --- env-drift y build-password -----------------------------------------
esperado 1 env-drift "detecta una clave derivada divergente" \
  -- check_env_drift "$(env_con "APEX_DB_IMAGE=${IMAGE_NAME}:${IMAGE_TAG}" 'ORDS_TAG=99.9.9')"
esperado 3 env-drift "sin .env es SKIP" -- check_env_drift "${TMP}/no_existe_env"
esperado 1 build-password "detecta espacio"  -- check_build_password X 'a b'
esperado 1 build-password "detecta vacia"    -- check_build_password X ''
esperado 1 build-password "detecta &"        -- check_build_password X 'a&b'
esperado 0 build-password "acepta la default" -- check_build_password X 'Apex_Lab_2026#'

# ---------------------------------------------------------------------------
# End to end: los codigos de salida y la deteccion de modo
# ---------------------------------------------------------------------------
printf '\nEnd to end de doctor.sh\n\n'

# Un "proyecto derivado": compose.yml + .env + init/ + la unidad portable.
PROY="${TMP}/proyecto"
mkdir -p "${PROY}/scripts/lib" "${PROY}/init" "${PROY}/cache/apex/$(dirname "${ORDS_STATIC_PROBE}")"
cp "${REPO}/doctor.sh" "${PROY}/"
cp "${REPO}"/scripts/lib/*.sh "${PROY}/scripts/lib/"
cp "${REPO}/compose.yml" "${PROY}/"
# El .env sale de .env.example, NO del .env local: asi el test es hermetico
# —no depende de como quedo configurada esta maquina— y corre igual en un
# checkout limpio de CI, donde .env no existe porque lo genera ./build.sh.
cp "${REPO}/.env.example" "${PROY}/.env"
: > "${PROY}/cache/apex/${ORDS_STATIC_PROBE}"
printf '#!/bin/sh\n' > "${PROY}/init/01_workspace.sh" && chmod +x "${PROY}/init/01_workspace.sh"

e2e() { # e2e <rc esperado> <descripcion> <dir> [args...]
  local want="$1" desc="$2" dir="$3"; shift 3
  local out got=0
  out="$(cd "${dir}" && ./doctor.sh --static "$@" 2>&1)" || got=$?
  E2E_OUT="${out}"
  if [[ "${got}" -eq "${want}" ]]; then
    N_PASS=$((N_PASS+1)); printf '  %sok%s    %-24s %s\n' "${C_G}" "${C_0}" "exit-code" "${desc}"
  else
    N_FAIL=$((N_FAIL+1)); printf '  %sFALLO%s %-24s %s (esperaba %s, dio %s)\n' \
      "${C_R}" "${C_0}" "exit-code" "${desc}" "${want}" "${got}"
    printf '%s\n' "${out}" | sed 's/^/        /'
  fi
}

e2e 0 "proyecto sano da 0" "${PROY}"
if grep -q 'modo proyecto' <<< "${E2E_OUT}" && grep -qE '\[SKIP\] +profile-match' <<< "${E2E_OUT}"; then
  N_PASS=$((N_PASS+1)); printf '  %sok%s    %-24s %s\n' "${C_G}" "${C_0}" "modo-proyecto" "detecta el modo y SKIPea lo build-side"
else
  N_FAIL=$((N_FAIL+1)); printf '  %sFALLO%s %-24s %s\n' "${C_R}" "${C_0}" "modo-proyecto" "no detecto el modo o no SKIPeo"
  printf '%s\n' "${E2E_OUT}" | sed 's/^/        /'
fi

sed -i 's/^BIND_ADDR=.*/BIND_ADDR=0.0.0.0/' "${PROY}/.env"
e2e 2 "solo WARN da 2" "${PROY}"
sed -i 's/^BIND_ADDR=.*/BIND_ADDR=127.0.0.1/' "${PROY}/.env"

chmod -x "${PROY}/init/01_workspace.sh"
e2e 1 "un FAIL da 1" "${PROY}"
chmod +x "${PROY}/init/01_workspace.sh"

e2e 0 "el repo real esta sano" "${REPO}"

# ---------------------------------------------------------------------------
printf '\n  %s%d pasaron%s' "${C_G}" "${N_PASS}" "${C_0}"
[[ ${N_FAIL} -eq 0 ]] || printf '   %s%d fallaron%s' "${C_R}" "${N_FAIL}" "${C_0}"
printf '\n\n'
[[ ${N_FAIL} -eq 0 ]]
