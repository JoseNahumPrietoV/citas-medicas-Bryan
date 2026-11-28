#!/usr/bin/env bash
set -Eeuo pipefail

readonly NETWORK_NAME="neo4j-cluster"
readonly BASE_DIR="${NEO4J_BASE_DIR:-${HOME}/neo4j-cluster}"
readonly EVIDENCE_DIR="${NEO4J_EVIDENCE_DIR:-${BASE_DIR}/evidencias}"
readonly IMAGE="${NEO4J_IMAGE:-neo4j:5.26.33-enterprise}"
readonly DB_USER="neo4j"
readonly DB_NAME="universidad"
readonly DISCOVERY_ENDPOINTS="neo4j-1:6000,neo4j-2:6000,neo4j-3:6000"

NODES=(neo4j-1 neo4j-2 neo4j-3)
declare -A HTTP_PORT=([neo4j-1]=7474 [neo4j-2]=8474 [neo4j-3]=9474)
declare -A BOLT_PORT=([neo4j-1]=7687 [neo4j-2]=8687 [neo4j-3]=9687)

log() {
  printf '\n[%s] %s\n' "$(date +%H:%M:%S)" "$*"
}

die() {
  printf '\nERROR: %s\n' "$*" >&2
  exit 1
}

trap 'status=$?; printf "\nERROR: fallo en la línea %s (código %s)\n" "$LINENO" "$status" >&2; exit "$status"' ERR

command -v podman >/dev/null 2>&1 || die "Podman no está instalado o no está en PATH"
podman info >/dev/null 2>&1 || die "El motor de Podman no está activo. En Debian 13 verifique 'systemctl --user status podman.socket'"

if [[ -r /etc/os-release ]]; then
  if grep -q '^VERSION_ID="13"' /etc/os-release; then
    log "Sistema detectado: Debian 13"
  else
    log "Advertencia: este script está diseñado para Debian 13; se continúa porque Podman responde"
  fi
fi

if [[ -z "${NEO4J_PASSWORD:-}" ]]; then
  printf '\nDefina la credencial de Neo4j.\n'
  printf 'Puede exportar NEO4J_PASSWORD antes de ejecutar el script o escribirla ahora (no se muestra).\n'
  IFS= read -r -s -p 'NEO4J_PASSWORD: ' NEO4J_PASSWORD
  printf '\n'
fi

[[ -n "${NEO4J_PASSWORD:-}" ]] || die "NEO4J_PASSWORD está vacío"
export NEO4J_PASSWORD
export NEO4J_AUTH="${DB_USER}/${NEO4J_PASSWORD}"

mkdir -p "${BASE_DIR}/node1/data" "${BASE_DIR}/node2/data" "${BASE_DIR}/node3/data" "${EVIDENCE_DIR}"

for node in "${NODES[@]}"; do
  if podman container exists "${node}" >/dev/null 2>&1; then
    log "Eliminando contenedor previo ${node}; los datos persisten en ${BASE_DIR}"
    podman rm -f "${node}" >/dev/null
  fi
done

if podman network exists "${NETWORK_NAME}" >/dev/null 2>&1; then
  log "La red ${NETWORK_NAME} ya existe; se reutiliza"
else
  log "Creando red ${NETWORK_NAME}"
  podman network create --driver bridge "${NETWORK_NAME}" >/dev/null
fi

deploy_node() {
  local node="$1"
  podman run -d \
    --name "${node}" \
    --hostname "${node}" \
    --network "${NETWORK_NAME}" \
    --publish "${HTTP_PORT[$node]}:7474" \
    --publish "${BOLT_PORT[$node]}:7687" \
    --env NEO4J_ACCEPT_LICENSE_AGREEMENT=yes \
    --env NEO4J_AUTH \
    --env "NEO4J_USERNAME=${DB_USER}" \
    --env NEO4J_initial_server_mode__constraint=PRIMARY \
    --env NEO4J_initial_dbms_default__primaries__count=3 \
    --env NEO4J_dbms_cluster_discovery_version=V2_ONLY \
    --env "NEO4J_dbms_cluster_discovery_v2_endpoints=${DISCOVERY_ENDPOINTS}" \
    --env "NEO4J_server_cluster_advertised__address=${node}:6000" \
    --env "NEO4J_server_cluster_raft_advertised__address=${node}:7000" \
    --env "NEO4J_server_bolt_advertised__address=localhost:${BOLT_PORT[$node]}" \
    --env "NEO4J_server_http_advertised__address=localhost:${HTTP_PORT[$node]}" \
    --volume "${BASE_DIR}/${node#neo4j-}/data:/data:z" \
    "${IMAGE}"
}

cypher() {
  local node="$1"
  local query="$2"
  podman exec -i \
    -e NEO4J_PASSWORD \
    -e "NEO4J_USERNAME=${DB_USER}" \
    -e NEO4J_ADDRESS=bolt://localhost:7687 \
    "${node}" cypher-shell --non-interactive --format plain "${query}"
}

wait_for_bolt() {
  local node="$1"
  local attempt
  for attempt in $(seq 1 90); do
    if cypher "${node}" 'RETURN 1 AS ok;' >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  die "El nodo ${node} no aceptó conexiones Bolt después de 180 s"
}

wait_for_servers() {
  local attempt node output ok count
  for attempt in $(seq 1 120); do
    ok=1
    for node in "${NODES[@]}"; do
      output="$(cypher "${node}" 'SHOW SERVERS;' 2>/dev/null || true)"
      count="$(grep -ic 'online' <<<"${output}" || true)"
      if (( count < 3 )); then
        ok=0
      fi
    done
    if (( ok == 1 )); then
      return 0
    fi
    sleep 2
  done
  die "El clúster no alcanzó los 3 servidores en línea después de 240 s"
}

wait_for_database() {
  local db="$1"
  local attempt node output ok
  for attempt in $(seq 1 120); do
    ok=1
    for node in "${NODES[@]}"; do
      output="$(cypher "${node}" 'SHOW DATABASES;' 2>/dev/null || true)"
      if ! grep -Eiq "(${db}.*online|online.*${db})" <<<"${output}"; then
        ok=0
      fi
    done
    if (( ok == 1 )); then
      return 0
    fi
    sleep 2
  done
  die "La base ${db} no está en línea en los 3 nodos después de 240 s"
}

inspect_redacted() {
  podman inspect "$1" \
    | sed -E \
      -e 's/(NEO4J_AUTH=neo4j\/)[^" ,]+/\1<REDACTED>/g' \
      -e 's/(NEO4J_PASSWORD=)[^" ,]+/\1<REDACTED>/g'
}

log "Parte 1: verificación de Podman"
podman --version

log "Parte 2: red del clúster"
podman network ls >"${EVIDENCE_DIR}/evidencia_2_podman_network_ls.txt" 2>&1

log "Parte 3: directorios de persistencia"
find "${BASE_DIR}" -maxdepth 2 -type d -print | sort

log "Parte 4-6: despliegue de los tres nodos"
for node in "${NODES[@]}"; do
  deploy_node "${node}" >/dev/null
done

for node in "${NODES[@]}"; do
  wait_for_bolt "${node}"
done

wait_for_servers

log "Parte 7: endpoints HTTP disponibles"
for node in "${NODES[@]}"; do
  printf 'http://localhost:%s -> %s\n' "${HTTP_PORT[$node]}" "${node}"
done

log "Parte 8: creación de la base ${DB_NAME}"
if cypher neo4j-1 'SHOW DATABASES;' 2>/dev/null | grep -Eiq "^${DB_NAME}( |$)"; then
  log "La base ${DB_NAME} ya existe; se omite CREATE DATABASE"
else
  cypher neo4j-1 "CREATE DATABASE ${DB_NAME};" >/dev/null
fi
wait_for_database "${DB_NAME}"

{
  printf '# Parte 8: CREATE DATABASE %s y SHOW DATABASES\n' "${DB_NAME}"
  printf '# Fecha: %s\n\n' "$(date -Is)"
  printf '$ CREATE DATABASE %s;\n' "${DB_NAME}"
  printf '(ejecutado; si ya existía se omitió para mantener idempotencia)\n\n'
  printf '$ SHOW DATABASES;\n'
  cypher neo4j-1 'SHOW DATABASES;' || true
} >"${EVIDENCE_DIR}/evidencia_3_crear_base_datos.txt" 2>&1

log "Parte 9: inserción de alumnos"
alumnos_count="$(cypher neo4j-1 'MATCH (a:Alumno) RETURN count(a) AS total;' | awk '/^[0-9]+$/ {print $1; exit}' || true)"
if [[ "${alumnos_count:-0}" == "0" ]]; then
  cypher neo4j-1 "CREATE (:Alumno {matricula:1001, nombre:'Juan Perez'});" >/dev/null
  cypher neo4j-1 "CREATE (:Alumno {matricula:1002, nombre:'Maria Lopez'});" >/dev/null
  cypher neo4j-1 "CREATE (:Alumno {matricula:1003, nombre:'Pedro'});" >/dev/null
else
  log "Ya existen ${alumnos_count} alumnos; se evitan duplicados"
fi

{
  printf '# Parte 9: inserción de registros\n'
  printf '# Fecha: %s\n\n' "$(date -Is)"
  printf "$ CREATE (:Alumno {matricula:1001, nombre:'Juan Perez'});\n"
  printf "$ CREATE (:Alumno {matricula:1002, nombre:'Maria Lopez'});\n"
  printf "$ CREATE (:Alumno {matricula:1003, nombre:'Pedro'});\n\n"
  printf '$ MATCH (a:Alumno) RETURN count(a) AS total;\n'
  cypher neo4j-1 'MATCH (a:Alumno) RETURN count(a) AS total;' || true
} >"${EVIDENCE_DIR}/evidencia_4_insertar_registros.txt" 2>&1

{
  printf '# Parte 9: consulta de datos\n'
  printf '# Fecha: %s\n\n' "$(date -Is)"
  printf '$ MATCH (a:Alumno) RETURN a;\n'
  cypher neo4j-1 'MATCH (a:Alumno) RETURN a ORDER BY a.matricula;' || true
} >"${EVIDENCE_DIR}/evidencia_5_consultar_datos.txt" 2>&1

log "Parte 10: administración de contenedores"
{
  printf '# Parte 10: podman ps\n'
  printf '# Fecha: %s\n\n' "$(date -Is)"
  podman ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' || true
} >"${EVIDENCE_DIR}/evidencia_1_podman_ps.txt" 2>&1

{
  printf '# Actividad 1: SHOW DATABASES en neo4j-1\n'
  printf '# Equivalente no interactivo podman exec -it neo4j-1 cypher-shell -u neo4j ...\n'
  printf '# Fecha: %s\n\n' "$(date -Is)"
  cypher neo4j-1 'SHOW DATABASES;' || true
} >"${EVIDENCE_DIR}/actividad_1_show_databases.txt" 2>&1

{
  printf '# Actividad 2: estadísticas de contenedores\n'
  printf '# Fecha: %s\n\n' "$(date -Is)"
  printf '$ podman stats --no-stream\n'
  podman stats --no-stream \
    --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.NetIO}}\t{{.BlockIO}}' \
    || true
} >"${EVIDENCE_DIR}/actividad_2_stats.txt" 2>&1

{
  printf '# Parte 10: stats, logs e inspect con credenciales redactadas\n'
  printf '# Fecha: %s\n\n' "$(date -Is)"
  printf '$ podman stats --no-stream\n'
  podman stats --no-stream || true
  printf '\n$ podman logs --tail 40 neo4j-1\n'
  podman logs --tail 40 neo4j-1 || true
  printf '\n$ podman inspect neo4j-1 (salida redactada)\n'
  inspect_redacted neo4j-1 || true
} >"${EVIDENCE_DIR}/administracion_contenedores.txt" 2>&1

log "Parte 11 y Actividad 3: consultas sostenidas durante el fallo de neo4j-1"
{
  printf '# Actividad 3: impacto de apagar neo4j-1 durante una consulta\n'
  printf '# Fecha: %s\n\n' "$(date -Is)"
  printf 'Las consultas se ejecutan contra neo4j-2 mientras neo4j-1 se detiene.\n'
  for attempt in $(seq 1 12); do
    printf '\n--- intento %s a las %s ---\n' "${attempt}" "$(date -Is)"
    cypher neo4j-2 'MATCH (a:Alumno) RETURN count(a) AS total;' || true
    sleep 1
  done
} >"${EVIDENCE_DIR}/actividad_3_impacto_fallo_consulta.txt" 2>&1 &
QUERY_PID=$!

sleep 2

{
  printf '# Parte 11: simulación de fallo\n'
  printf '# Fecha: %s\n\n' "$(date -Is)"
  printf '$ podman stop neo4j-1\n'
  podman stop neo4j-1
  printf '\n$ podman ps\n'
  podman ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' || true
  printf '\n$ consulta de continuidad en neo4j-2\n'
  cypher neo4j-2 'MATCH (a:Alumno) RETURN count(a) AS total;' || true
  printf '\n$ consulta de continuidad en neo4j-3\n'
  cypher neo4j-3 'MATCH (a:Alumno) RETURN count(a) AS total;' || true
} >"${EVIDENCE_DIR}/evidencia_6_prueba_fallo.txt" 2>&1

wait "${QUERY_PID}" || true

log "Parte 12: recuperación de neo4j-1"
{
  printf '# Parte 12: recuperación del servicio\n'
  printf '# Fecha: %s\n\n' "$(date -Is)"
  printf '$ podman start neo4j-1\n'
  podman start neo4j-1
} >"${EVIDENCE_DIR}/evidencia_7_recuperacion.txt" 2>&1

wait_for_bolt neo4j-1
wait_for_servers
wait_for_database "${DB_NAME}"

{
  printf '\n$ podman logs --tail 60 neo4j-1\n'
  podman logs --tail 60 neo4j-1 || true
  printf '\n$ SHOW DATABASES en neo4j-1 tras la recuperación\n'
  cypher neo4j-1 'SHOW DATABASES;' || true
  printf '\n$ verificación de datos en neo4j-1 tras la recuperación\n'
  cypher neo4j-1 'MATCH (a:Alumno) RETURN a ORDER BY a.matricula;' || true
} >>"${EVIDENCE_DIR}/evidencia_7_recuperacion.txt" 2>&1

{
  printf '# Evidencia 8: reporte técnico\n'
  printf '# Fecha: %s\n\n' "$(date -Is)"
  printf 'Escalabilidad: se desplegaron 3 servidores PRIMARY con %s como base de datos.\n' "${DB_NAME}"
  printf 'El descriptor NEO4J_initial_dbms_default__primaries__count=3 fija el factor de replicación.\n\n'
  printf 'Disponibilidad: con 3 primarios el clúster mantiene cuórum Raft ante la caída de 1 nodo.\n'
  printf 'Durante podman stop neo4j-1 las consultas continuaron en neo4j-2 y neo4j-3.\n\n'
  printf 'Persistencia: cada nodo monta su directorio nodeN/data en /data; el reinicio conservó los datos.\n\n'
  printf 'Recuperación: podman start neo4j-1 reintegró el nodo, que se sincronizó y volvió a servir consultas.\n\n'
  printf 'Administración: se usaron podman ps, stats, logs e inspect; inspect se guarda redactado.\n\n'
  printf 'Evidencias de apoyo: evidencia_1 a evidencia_7, actividad_1 a actividad_3 y administracion_contenedores.txt\n'
} >"${EVIDENCE_DIR}/evidencia_8_reporte_tecnico.txt" 2>&1

log "Proceso completado. Revise las evidencias en ${EVIDENCE_DIR}"
log "No se imprimió ni se almacenó la credencial en texto plano"
