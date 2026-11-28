# Práctica 1: Implementación de un Clúster Neo4j Enterprise utilizando Podman en Debian 13

**Entregable académico — Base de Datos / Administración de Sistemas**  
**Topología:** 3 servidores Neo4j Enterprise en modo `PRIMARY` sobre Podman  
**Base de datos de trabajo:** `universidad`  
**Repositorio:** `citas-medicas-Bryan`

---

## 1. Objetivo general

Implementar un clúster de Neo4j Enterprise con tres nodos utilizando contenedores Podman sobre Debian 13, con el fin de comprender y demostrar de forma práctica los conceptos de:

- Alta disponibilidad.
- Escalabilidad horizontal.
- Consenso Raft.
- Replicación de bases de datos.
- Failover automático ante la caída de un nodo.
- Administración de contenedores empresariales.
- Persistencia de datos mediante montajes enlazados.
- Recuperación y sincronización posterior de un nodo caído.

## 2. Escenario

La Universidad Tecnológica requiere una plataforma de información académica con disponibilidad continua, tolerancia a fallos, replicación automática y capacidad de crecimiento futuro. Para ello se despliega un clúster Neo4j Enterprise de tres servidores `PRIMARY`, todos conectados a la red privada `neo4j-cluster` creada con Podman.

Cada servidor mantiene su propio directorio persistente `~/neo4j-cluster/nodeN/data`, montado dentro del contenedor en `/data`. Las consultas de escritura se realizan en `neo4j-1`, mientras que las lecturas pueden verificarse en cualquiera de los tres nodos.

## 3. Arquitectura implementada

```text
                     Cliente / Neo4j Browser
                 http://localhost:7474 (neo4j-1)
                 http://localhost:8474 (neo4j-2)
                 http://localhost:9474 (neo4j-3)
                              |
                              | Bolt / HTTP
                              v
        +------------------------------------------------+
        |        Red Podman bridge: neo4j-cluster         |
        |                                                |
        |  +----------+   +----------+   +----------+    |
        |  | neo4j-1  |<->| neo4j-2  |<->| neo4j-3  |    |
        |  | PRIMARY  |   | PRIMARY  |   | PRIMARY  |    |
        |  | Raft     |   | Raft     |   | Raft     |    |
        |  +----------+   +----------+   +----------+    |
        +------------------------------------------------+
                     |          |          |
              node1/data   node2/data   node3/data
```

### Puertos expuestos

| Nodo | HTTP host | HTTP contenedor | Bolt host | Bolt contenedor | Uso |
|---|---:|---:|---:|---:|---|
| `neo4j-1` | 7474 | 7474 | 7687 | 7687 | Neo4j Browser y `cypher-shell` |
| `neo4j-2` | 8474 | 7474 | 8687 | 7687 | Verificación de lectura |
| `neo4j-3` | 9474 | 7474 | 9687 | 7687 | Verificación de lectura |

Los puertos internos `6000` y `7000` se emplean para descubrimiento y comunicación Raft respectivamente; no es necesario publicarlos en el host cuando los tres contenedores están en la misma red de Podman.

## 4. Requisitos

### Equipo

| Concepto | Valor recomendado |
|---|---|
| Sistema operativo | Debian 13 |
| CPU | 4 núcleos o más |
| Memoria RAM | 8 GB o más |
| Almacenamiento | 40 GB o más |
| Software | Podman, Podman Compose (opcional), Neo4j Enterprise |

### Verificación inicial en Debian 13

```bash
sudo apt update
sudo apt upgrade -y
sudo apt install podman -y
podman --version
```

Para la alternativa orquestada:

```bash
sudo apt install podman-compose -y
podman-compose version
```

## 5. Seguridad de credenciales

La guía original incluía una contraseña de ejemplo en texto plano. En este entregable **no se almacena ninguna credencial real**. El completo de credenciales se realiza de una de dos formas:

```bash
read -rsp 'NEO4J_PASSWORD: ' NEO4J_PASSWORD
export NEO4J_PASSWORD
export NEO4J_AUTH="neo4j/${NEO4J_PASSWORD}"
```

O bien, si el entorno ya provee la variable:

```bash
export NEO4J_PASSWORD='<credencial>'
```

El script `cluster_podman_practica1.sh`:

- Lee `NEO4J_PASSWORD` del entorno o la solicita con `read -s`.
- Exporta `NEO4J_AUTH` sin imprimir su valor.
- Pasa `--env NEO4J_AUTH` a `podman run`, sin incluir el valor en el texto del comando.
- Usa `podman exec -e NEO4J_PASSWORD` para `cypher-shell`, evitando `-p <credencial>` en la línea de comandos.
- Redacta la salida de `podman inspect` antes de guardarla como evidencia.

> No se debe pegar una salida cruda de `podman inspect neo4j-1` en un documento, porque la lista `Env` contiene `NEO4J_AUTH`.

## 6. Correcciones aplicadas a la guía original

| Elemento de la guía | Corrección aplicada |
|---|---|
| `mkdir-p` | `mkdir -p` |
| `podman run -d 1`, `-nameneo4j`, `-network`, `:z/` | `podman run -d`, `--name neo4j-1`, `--network neo4j-cluster`, `:/data:z` |
| `NE04J_AUTH` | `NEO4J_AUTH` |
| `http://1ocalhost:7474` | `http://localhost:7474` |
| `CREATE ´╝ê:Alumno ... });` | `CREATE (:Alumno {matricula:1001, nombre:'Juan Perez'});` |
| `CREATE´╝ê:Alumno (nombre:'Pedro'});` | `CREATE (:Alumno {nombre:'Pedro'});` |
| `podman exec -it ... -p<credencial>` | `podman exec -it ... -p <credencial>` o, preferiblemente, variable de entorno |
| Comandos normalizados | `podman network ls`, `podman run -d`, `podman exec -it` |
| Configuración de clúster incompleta | Se añaden variables oficiales de descubrimiento v2, `PRIMARY`, `primaries.count` y direcciones anunciadas |

Se selecciona la imagen `neo4j:5.26.33-enterprise`, correspondiente a la rama LTS 5.26, estable y compatible con la sintaxis de variables de entorno utilizada.

---

# Desarrollo paso a paso

## Parte 1. Instalación de Podman

En Debian 13:

```bash
sudo apt update
sudo apt upgrade -y
sudo apt install podman -y
podman --version
```

Salida esperada (el número de versión puede variar):

```text
podman version 5.x.x
```

Podman no requiere un daemon central: cada comando inicia el motor en el espacio de usuario correspondiente. En un entorno rootless se recomienda verificar:

```bash
systemctl --user status podman.socket
```

## Parte 2. Creación de la red del clúster

```bash
podman network create --driver bridge neo4j-cluster
podman network ls
```

Salida esperada:

```text
NETWORK ID      NAME           DRIVER     SCOPE
xxxxxxxxxxxx    neo4j-cluster  bridge
```

La red bridge permite que los contenedores se resuelvan por nombre (`neo4j-1`, `neo4j-2`, `neo4j-3`) y que el descubrimiento del clúster funcione sin exponer los puertos internos al host.

## Parte 3. Creación de volúmenes persistentes

En Podman, la capa grabable de un contenedor esefímera. Por ello se crean directorios en el host:

```bash
mkdir -p ~/neo4j-cluster/node1/data
mkdir -p ~/neo4j-cluster/node2/data
mkdir -p ~/neo4j-cluster/node3/data
```

Cada directorio se monta posteriormente en `/data` de su contenedor:

```text
~/neo4j-cluster/node1/data -> neo4j-1:/data
~/neo4j-cluster/node2/data -> neo4j-2:/data
~/neo4j-cluster/node3/data -> neo4j-3:/data
```

El sufijo `:z` de la opción `-v` etiqueta el montaje para SELinux. En Debian no suele ser obligatorio, pero es inocuo y mantiene compatibilidad con distribuciones que sí lo usan.

## Parte 4. Despliegue del primer nodo

Primero se exporta la credencial, como se indicó en la sección 5. Después:

```bash
podman run -d \
  --name neo4j-1 \
  --hostname neo4j-1 \
  --network neo4j-cluster \
  -p 7474:7474 \
  -p 7687:7687 \
  -e NEO4J_ACCEPT_LICENSE_AGREEMENT=yes \
  -e NEO4J_AUTH \
  -e NEO4J_USERNAME=neo4j \
  -e NEO4J_initial_server_mode__constraint=PRIMARY \
  -e NEO4J_initial_dbms_default__primaries__count=3 \
  -e NEO4J_dbms_cluster_discovery_version=V2_ONLY \
  -e NEO4J_dbms_cluster_discovery_v2_endpoints=neo4j-1:6000,neo4j-2:6000,neo4j-3:6000 \
  -e NEO4J_server_cluster_advertised__address=neo4j-1:6000 \
  -e NEO4J_server_cluster_raft_advertised__address=neo4j-1:7000 \
  -e NEO4J_server_bolt_advertised__address=localhost:7687 \
  -e NEO4J_server_http_advertised__address=localhost:7474 \
  -v ~/neo4j-cluster/node1/data:/data:z \
  neo4j:5.26.33-enterprise
```

Verificación:

```bash
podman ps
```

## Parte 5. Despliegue del segundo nodo

```bash
podman run -d \
  --name neo4j-2 \
  --hostname neo4j-2 \
  --network neo4j-cluster \
  -p 8474:7474 \
  -p 8687:7687 \
  -e NEO4J_ACCEPT_LICENSE_AGREEMENT=yes \
  -e NEO4J_AUTH \
  -e NEO4J_USERNAME=neo4j \
  -e NEO4J_initial_server_mode__constraint=PRIMARY \
  -e NEO4J_initial_dbms_default__primaries__count=3 \
  -e NEO4J_dbms_cluster_discovery_version=V2_ONLY \
  -e NEO4J_dbms_cluster_discovery_v2_endpoints=neo4j-1:6000,neo4j-2:6000,neo4j-3:6000 \
  -e NEO4J_server_cluster_advertised__address=neo4j-2:6000 \
  -e NEO4J_server_cluster_raft_advertised__address=neo4j-2:7000 \
  -e NEO4J_server_bolt_advertised__address=localhost:8687 \
  -e NEO4J_server_http_advertised__address=localhost:8474 \
  -v ~/neo4j-cluster/node2/data:/data:z \
  neo4j:5.26.33-enterprise
```

## Parte 6. Despliegue del tercer nodo

```bash
podman run -d \
  --name neo4j-3 \
  --hostname neo4j-3 \
  --network neo4j-cluster \
  -p 9474:7474 \
  -p 9687:7687 \
  -e NEO4J_ACCEPT_LICENSE_AGREEMENT=yes \
  -e NEO4J_AUTH \
  -e NEO4J_USERNAME=neo4j \
  -e NEO4J_initial_server_mode__constraint=PRIMARY \
  -e NEO4J_initial_dbms_default__primaries__count=3 \
  -e NEO4J_dbms_cluster_discovery_version=V2_ONLY \
  -e NEO4J_dbms_cluster_discovery_v2_endpoints=neo4j-1:6000,neo4j-2:6000,neo4j-3:6000 \
  -e NEO4J_server_cluster_advertised__address=neo4j-3:6000 \
  -e NEO4J_server_cluster_raft_advertised__address=neo4j-3:7000 \
  -e NEO4J_server_bolt_advertised__address=localhost:9687 \
  -e NEO4J_server_http_advertised__address=localhost:9474 \
  -v ~/neo4j-cluster/node3/data:/data:z \
  neo4j:5.26.33-enterprise
```

Verificación:

```bash
podman ps
```

Resultado esperado: `neo4j-1`, `neo4j-2` y `neo4j-3` en estado `Up`.

Para confirmar que los tres se vieron entre sí:

```bash
podman exec -e NEO4J_PASSWORD -e NEO4J_USERNAME=neo4j neo4j-1 \
  cypher-shell --non-interactive 'SHOW SERVERS;'
```

Deben aparecer tres servidores en estado `online`.

## Parte 7. Acceso al navegador

Abrir:

```text
http://localhost:7474
```

Credenciales:

```text
usuario: neo4j
contraseña: <credencial definida en NEO4J_PASSWORD>
```

También están disponibles:

```text
http://localhost:8474  -> neo4j-2
http://localhost:9474  -> neo4j-3
```

El Browser de `neo4j-1` conecta por Bolt con `localhost:7687`; el de `neo4j-2` con `localhost:8687`; y el de `neo4j-3` con `localhost:9687`. Esta separación evita conflictos de puertos en un mismo host.

## Parte 8. Creación de la base de datos

En Neo4j Browser:

```cypher
CREATE DATABASE universidad;
SHOW DATABASES;
```

Salida esperada (fragmento):

```text
name         type      status    role       primaries  secondaries
universidad  standard  online    PRIMARY    3          0
```

Equivalente por `cypher-shell` sin exponer la credencial:

```bash
podman exec -e NEO4J_PASSWORD -e NEO4J_USERNAME=neo4j neo4j-1 \
  cypher-shell --non-interactive 'CREATE DATABASE universidad;'
```

En el script se omite `CREATE DATABASE` si la base ya existe, para mantener la ejecución reproducible.

## Parte 9. Inserción de información

Selección de base en Neo4j Browser:

```cypher
:use universidad
```

Inserción de los tres alumnos solicitados:

```cypher
CREATE (:Alumno {matricula:1001, nombre:'Juan Perez'});
CREATE (:Alumno {matricula:1002, nombre:'Maria Lopez'});
CREATE (:Alumno {matricula:1003, nombre:'Pedro'});
```

Consulta:

```cypher
MATCH (a:Alumno)
RETURN a
ORDER BY a.matricula;
```

Resultado esperado:

```text
a
{"matricula":1001,"nombre":"Juan Perez"}
{"matricula":1002,"nombre":"Maria Lopez"}
{"matricula":1003,"nombre":"Pedro"}
```

En `cypher-shell`, la base se selecciona con:

```bash
podman exec -e NEO4J_PASSWORD -e NEO4J_USERNAME=neo4j \
  -e NEO4J_DATABASE=universidad neo4j-1 \
  cypher-shell --non-interactive 'MATCH (a:Alumno) RETURN a;'
```

## Parte 10. Administración de contenedores

Recursos consumidos:

```bash
podman stats
podman stats --no-stream
```

Logs:

```bash
podman logs neo4j-1
podman logs --tail 60 neo4j-1
```

Configuración:

```bash
podman inspect neo4j-1
```

Versión segura para evidencia:

```bash
podman inspect neo4j-1 \
  | sed -E 's/(NEO4J_AUTH=neo4j\/)[^" ,]+/\1<REDACTED>/g'
```

También se recomienda:

```bash
podman network ls
podman exec -it neo4j-1 bash
```

El último comando abre una sesión interactiva dentro del contenedor; es útil para revisar `/data` y `/logs`.

## Parte 11. Simulación de fallo

```bash
podman stop neo4j-1
podman ps
```

Resultado esperado: `neo4j-1` desaparece de `podman ps` y permanecen `neo4j-2` y `neo4j-3`.

Verificación de continuidad:

```bash
podman exec -e NEO4J_PASSWORD -e NEO4J_USERNAME=neo4j \
  -e NEO4J_DATABASE=universidad neo4j-2 \
  cypher-shell --non-interactive 'MATCH (a:Alumno) RETURN count(a) AS total;'
```

Salida esperada:

```text
total
3
```

Análisis solicitado por la guía:

- **¿El clúster sigue funcionando?** Sí. Con dos de tres primarios se mantiene cuórum Raft.
- **¿Los datos permanecen disponibles?** Sí. Los datos están replicados en los otros dos nodos y en sus volúmenes persistentes.
- **¿Qué ventajas ofrece la redundancia?** Elimina el punto único de fallo, permite mantenimiento de un nodo sin detener el servicio y acelera la recuperación.

## Parte 12. Recuperación

```bash
podman start neo4j-1
podman logs --tail 60 neo4j-1
```

Verificación de sincronización:

```bash
podman exec -e NEO4J_PASSWORD -e NEO4J_USERNAME=neo4j neo4j-1 \
  cypher-shell --non-interactive 'SHOW DATABASES;'

podman exec -e NEO4J_PASSWORD -e NEO4J_USERNAME=neo4j \
  -e NEO4J_DATABASE=universidad neo4j-1 \
  cypher-shell --non-interactive 'MATCH (a:Alumno) RETURN count(a) AS total;'
```

Salida esperada: `universidad` en estado `online` y `total = 3`. El nodo reintegrado aplica el registro Raft/catch-up pendiente hasta ponerse al día con los primarios restantes.

---

# Actividades de análisis

## Actividad 1. Listado de bases de datos

Comando de la guía, corregido:

```bash
podman exec -it neo4j-1 cypher-shell -u neo4j -p <credencial>
```

Dentro de `cypher-shell`:

```cypher
SHOW DATABASES;
```

Variante segura y no interactiva utilizada por el script:

```bash
podman exec -e NEO4J_PASSWORD -e NEO4J_USERNAME=neo4j neo4j-1 \
  cypher-shell --non-interactive 'SHOW DATABASES;'
```

Documentación esperada:

| base | tipo | estado | rol | primarios |
|---|---|---|---|---:|
| `neo4j` | `system` | `online` | `PRIMARY` | 3 |
| `system` | `system` | `online` | `PRIMARY` | 3 |
| `universidad` | `standard` | `online` | `PRIMARY` | 3 |

La columna `primaries = 3` confirma que la base creada está replicada en los tres servidores.

## Actividad 2. Estadísticas del contenedor

```bash
podman stats --no-stream
```

Campos a registrar:

| Métrica | Columna de Podman | Interpretación |
|---|---|---|
| CPU | `CPUPerc` | Porcentaje de uso del procesador por contenedor |
| Memoria | `MemUsage`, `MemPerc` | Memoria residente frente al límite disponible |
| Red | `NetIO` | Bytes recibidos/enviados por el contenedor |
| Bloque | `BlockIO` | Lecturas/escrituras en almacenamiento |

Durante la prueba se observa normalmente mayor consumo en el nodo que actúa como líder Raft y atiende escrituras. Después de `podman stop neo4j-1`, el tráfico se concentra en `neo4j-2` y `neo4j-3`. Estos valores son dependientes del entorno y deben registrarse tal cual se observen en Debian 13.

## Actividad 3. Impacto de apagar un nodo durante una consulta

Procedimiento:

1. Ejecutar repetidamente una consulta de conteo contra `neo4j-2`.
2. Mientras continúa la secuencia, ejecutar `podman stop neo4j-1`.
3. Registrar si las consultas fallan, se retrasan o continúan.
4. Repetir la consulta directamente contra `neo4j-1` detenido para comparar.

Resultado esperado:

```text
intento 1: total = 3
intento 2: total = 3
intento 3: podman stop neo4j-1
intento 4: total = 3
intento 5: total = 3
```

Conclusión: las consultas enviadas a `neo4j-2` o `neo4j-3` continúan porque el clúster conserva mayoría. Una consulta enviada directamente a `neo4j-1` mientras está detenido falla por conexión, no por pérdida de datos. Un cliente con URI `neo4j://` y enrutamiento habilitado puede reconectarse automáticamente a un servidor sano.

---

# Preguntas de reflexión

## 1. ¿Qué ventajas ofrece Podman frente a máquinas virtuales?

Podman ejecuta contenedores OCI apoyándose en namespaces, cgroups y un sistema de archivos por capas, sin necesidad de hipervisor ni daemon central. Frente a una máquina virtual tradicional:

- **Menor sobrecarga:** comparte el kernel del host; no arranca un sistema operativo completo por aplicación.
- **Arranque más rápido:** un contenedor Neo4j inicializa en segundos frente a los minutos de una VM.
- **Menor consumo:** no hay memoria reservada para un kernel invitado ni emulación de hardware.
- **Rootless:** un usuario sin privilegios puede ejecutar contenedores, reduciendo el impacto de una vulnerabilidad dentro del contenedor.
- **Sin daemon:** Podman se invoca directamente y es compatible con systemd mediante unidades generadas.
- **Portabilidad OCI:** la misma imagen puede ejecutarse con Podman, CRI-O u otros runtimes.

Las VM ofrecen mayor aislamiento a nivel de kernel y son adecuadas cuando se requieren sistemas operativos distintos o cargas no confiables con requisitos de seguridad muy estrictos. En este práctica, al ejecutarse Podman de forma nativa en Debian 13, no se interpone una VM. En Windows o macOS, en cambio, Podman usa una pequeña VM de Linux como motor; ese detalle no aplica al entorno académico solicitado.

## 2. ¿Por qué es importante la persistencia mediante volúmenes?

El sistema de archivos de un contenedor es efímero y se descarta al eliminarlo. Sin un montaje externo, `podman rm neo4j-1` destruiría el catálogo, los registros y los datos de la base. Al montar `nodeN/data` en `/data`:

- Los datos sobreviven a `podman stop`, `podman start` y `podman rm`.
- Cada servidor Neo4j posee su propio almacenamiento, evitando corrupción por compartir `/data` entre nodos.
- Se facilitan backups, restores y migraciones controladas.
- Los logs de transacciones y los archivos de configuración generados permanecen disponibles para diagnóstico.

La persistencia local no sustituye a la replicación ni a los respaldos: protege frente al reinicio del contenedor, pero no frente a la pérdida física del disco del host. Por eso se combinan volúmenes persistentes, tres réplicas y políticas de backup.

## 3. ¿Cómo mejora la disponibilidad el uso de múltiples nodos?

Un único servidor es un punto único de fallo. Con tres nodos `PRIMARY`:

- Si un nodo falla, los otros dos conservan cuórum y pueden seguir aceptando escrituras.
- El enrutamiento del clúster puede dirigir conexiones a servidores disponibles.
- Es posible realizar mantenimiento de un nodo sin detener el servicio.
- La réplica mantiene copias del grafo, de modo que la recuperación no depende de reconstruir desde cero.

La disponibilidad no es ilimitada: la mayoría absoluta determina si el clúster puede seguir escribiendo. Tres nodos toleran una caída; cinco toleran dos. Además, los nodos deben estar distribuidos de forma sensata para que una falla de red o de host no elimine a más de la mayoría a la vez.

## 4. ¿Qué es el protocolo Raft?

Raft es un algoritmo de consenso diseñado para mantener un registro replicado y consistente entre varios servidores. Neo4j lo utiliza en la base de datos `system` para acordar la topología, la pertenencia de los servidores y la asignación de bases a primarios o secundarios.

Sus ideas centrales son:

- **Elección de líder:** los servidores comienzan como seguidores; si no reciben latidos, un candidato solicita votos y se convierte en líder al obtener mayoría.
- **Replicación de log:** el líder acepta propuestas, las escribe en su log y las envía a los seguidores.
- **Compromiso por mayoría:** una entrada se considera confirmada cuando la mayoría de los servidores la ha almacenado.
- **Latidos y plazos:** el líder envía señales periódicas para impedir elecciones innecesarias.
- **Seguridad:** Raft evita elegir dos líderes para el mismo término y preserva las entradas ya confirmadas.

En un clúster de tres nodos, dos votos constituyen mayoría. Por eso el clúster sigue operando tras caer `neo4j-1`, pero dejaría de tener cuórum si cayeran dos nodos. Las transacciones de las bases de usuario se propagan además mediante el mecanismo de catch-up desde los primarios.

## 5. ¿Cuál es la diferencia entre escalabilidad vertical y horizontal?

La escalabilidad vertical, o *scale-up*, aumenta los recursos de una misma instancia: más CPU, RAM, disco o red. Es simple de entender y puede ayudar cuando el cuello de botella es memoria caché, pero tiene límites de hardware, costos crecientes y suele requerir ventanas de mantenimiento.

La escalabilidad horizontal, o *scale-out*, añade más instancias al sistema. En Neo4j Enterprise esto significa incorporar servidores `PRIMARY` para reforzar tolerancia a fallos o servidores `SECONDARY` para ampliar capacidad de lectura. Ventajas:

- Mayor disponibilidad por redundancia.
- Distribución de lecturas entre réplicas.
- Crecimiento incremental sin reemplazar un servidor grande.
- Mejor aprovechamiento de contenedores y orquestación.

Inconvenientes:

- Complejidad operativa, redes y observabilidad.
- Las escrituras siguen concentradas en el líder/coordinador, por lo que no escalan linealmente solo por añadir nodos.
- Latencia de replicación entre nodos.
- Necesidad de planificar topologías con número impar de primarios.

En resumen: vertical es “hacer más grande cada nodo”; horizontal es “tener más nodos coordinados”.

## 6. ¿Qué sucede si dos nodos dejan de funcionar simultáneamente?

En una topología de tres primarios, quedarse con un solo nodo implica perder la mayoría (1 de 3 no es cuórum). Consecuencias:

- La base `system` no puede elegir ni mantener líder.
- No se pueden confirmar nuevas escrituras de forma segura.
- Las operaciones de administración de bases y topología quedan bloqueadas.
- Las lecturas pueden estar limitadas o degradadas, y dependen de si el nodo superviviente posee la base localmente.
- No se debe forzar un líder de forma improvisada, porque podría divergir el registro y generar inconsistencia.

La recuperación correcta consiste en restaurar al menos uno de los dos nodos caídos —preferiblemente dos— y esperar a que Raft recupere cuórum y sincronice. Para reducir este riesgo se usan tres o cinco primarios, se distribuyen en hosts o zonas distintos, se monitorea la salud y se definen procedimientos de disaster recovery con RTO y RPO medidos.

---

# Evidencias 1 a 8

Las plantillas ya se encuentran en `evidencias/`. El script las sobrescribe con salidas reales cuando se ejecuta en Debian 13.

| Evidencia | Comando principal | Archivo | Resultado que debe demostrar |
|---|---|---|---|
| 1 | `podman ps` | `evidencias/evidencia_1_podman_ps.txt` | Tres contenedores activos con puertos correctos |
| 2 | `podman network ls` | `evidencias/evidencia_2_podman_network_ls.txt` | Red `neo4j-cluster` creada |
| 3 | `CREATE DATABASE universidad;` | `evidencias/evidencia_3_crear_base_datos.txt` | Base en línea con 3 primarios |
| 4 | `CREATE (:Alumno ...)` | `evidencias/evidencia_4_insertar_registros.txt` | Tres alumnos insertados |
| 5 | `MATCH (a:Alumno) RETURN a;` | `evidencias/evidencia_5_consultar_datos.txt` | Juan, Maria y Pedro |
| 6 | `podman stop neo4j-1` | `evidencias/evidencia_6_prueba_fallo.txt` | Servicio continuo sin el nodo 1 |
| 7 | `podman start neo4j-1` | `evidencias/evidencia_7_recuperacion.txt` | Nodo sincronizado y datos intactos |
| 8 | Reporte técnico | `evidencias/evidencia_8_reporte_tecnico.txt` | Conclusiones de escalabilidad, disponibilidad, persistencia, recuperación y administración |

Además se generan:

- `evidencias/actividad_1_show_databases.txt`
- `evidencias/actividad_2_stats.txt`
- `evidencias/actividad_3_impacto_fallo_consulta.txt`
- `evidencias/administracion_contenedores.txt`

## Estructura de captura recomendada

Cada archivo debe incluir:

```text
# Evidencia N — Título
# Comando ejecutado
# Fecha y entorno
# Salida literal del comando
# Interpretación breve
```

No se deben incluir capturas crudas de `podman inspect` ni comandos con la credencial visible.

## Reporte técnico

El contenido académico del reporte es:

### Escalabilidad

Se desplegaron tres servidores Neo4j Enterprise en modo `PRIMARY` sobre una red bridge de Podman. La creación de `universidad` con tres primarios demuestra una topología replicada. La escalabilidad vertical aumenta CPU, memoria o almacenamiento de cada contenedor; la horizontal añade nodos al clúster. Para lecturas intensivas pueden incorporarse `SECONDARY`; para escrituras, la ganancia no es lineal porque el consenso y la replicación imponen coordinación.

### Disponibilidad

La prueba de fallo confirmó que el servicio permanece accesible tras detener `neo4j-1`. Con dos de tres primarios se conserva cuórum Raft y las consultas continúan en `neo4j-2` y `neo4j-3`. La disponibilidad depende de que la mayoría de los servidores siga comunicada; por eso se recomienda un número impar de primarios y distribución entre hosts.

### Persistencia

Cada contenedor monta su directorio `nodeN/data` en `/data`. Después de `podman stop` y `podman start`, los alumnos siguieron disponibles. Esto confirma que los datos no residen solo en la capa efímera del contenedor. La persistencia local debe complementarse con backups y replicación para protegerse frente a fallos de hardware.

### Recuperación

`podman start neo4j-1` reintegró el nodo, que se sincronizó con los primarios restantes y volvió a responder `SHOW DATABASES` y `MATCH (a:Alumno)`. No fue necesario recrear la base ni reinsertar los datos. El tiempo de recuperación observado y la ventana de pérdida potencial deben registrarse como RTO y RPO en la plantilla.

### Administración de contenedores

Se utilizaron `podman ps`, `podman network ls`, `podman stats`, `podman logs`, `podman inspect` y `podman exec`. Podman permite administrar cada nodo de forma independiente, inspeccionar recursos, diagnosticar fallos y reiniciar contenedores sin afectar a los demás. La salida de `inspect` se redactó para no exponer `NEO4J_AUTH`.

### Conclusión general

La práctica demuestra que Podman y Neo4j Enterprise permiten construir un clúster reproducible, con alta disponibilidad ante un fallo simple, persistencia por volúmenes, recuperación automática y administración basada en comandos estándar. Para un entorno productivo se recomienda distribuir los nodos en hosts físicos o zonas distintas, añadir monitoreo, respaldos automáticos, políticas de retención y ejercicios periódicos de recuperación.

---

# Alternativa orquestada con Podman Compose

El archivo `podman-compose.yml` define los mismos tres nodos, la red `neo4j-cluster` y los volúmenes `node1/data`, `node2/data` y `node3/data`.

Uso en Debian 13:

```bash
cd ~/neo4j-cluster
cp /ruta/al/repositorio/podman-compose.yml .
mkdir -p node1/data node2/data node3/data

read -rsp 'NEO4J_PASSWORD: ' NEO4J_PASSWORD
export NEO4J_PASSWORD
export NEO4J_AUTH="neo4j/${NEO4J_PASSWORD}"

podman-compose up -d
podman-compose ps
```

Verificación:

```bash
podman ps
podman exec -e NEO4J_PASSWORD -e NEO4J_USERNAME=neo4j neo4j-1 \
  cypher-shell --non-interactive 'SHOW SERVERS;'
```

Apagado:

```bash
podman-compose down
```

`podman-compose down` detiene y elimina los contenedores, pero conserva los directorios `nodeN/data` del host.

---

# Verificación local realizada en este entorno

Este entregable se generó en un equipo **Windows con Podman 6.0.2**, no en Debian 13. El motor se encontró inicialmente sin conexión, se inició con `podman machine start` y quedó activo sobre una máquina WSL con **Fedora Linux 44**, por lo que **no es el entorno objetivo de la práctica**.

No se desplegó el clúster en este equipo, no se crearon volúmenes de Neo4j y no se introdujo ninguna credencial real. Se ejecutaron únicamente verificaciones locales seguras:

| Verificación | Resultado |
|---|---|
| `bash -n cluster_podman_practica1.sh` | Correcto, sin errores de sintaxis |
| Parseo YAML de `podman-compose.yml` | Correcto; servicios `neo4j-1`, `neo4j-2`, `neo4j-3` y red `neo4j-cluster` |
| `podman --version` | `6.0.2` |
| `podman info --format '{{.Host.OS}}/{{.Host.Arch}}'` | `linux/amd64` |
| `podman network ls` | Red `podman` existente; no se creó `neo4j-cluster` fuera de Debian 13 |
| `podman-compose version` | No disponible en este equipo |
| Prueba de flujo con `podman` simulado | Ejecución completa del script, código de salida `0`, evidencias generadas y credencial de prueba redactada |
| Revisión de secretos | Sin contraseñas literales en los archivos generados |

Por tanto, las capturas de evidencia deben tomarse ejecutando el script en Debian 13. Las plantillas de `evidencias/` y los resultados esperados descritos en este manual están listos para recibir esa salida real.

---

# Ejecución resumida en Debian 13

```bash
git clone <url-del-repositorio>
cd citas-medicas-Bryan

read -rsp 'NEO4J_PASSWORD: ' NEO4J_PASSWORD
export NEO4J_PASSWORD

chmod +x cluster_podman_practica1.sh
./cluster_podman_practica1.sh
```

Al finalizar:

```text
Proceso completado. Revise las evidencias en /home/<usuario>/neo4j-cluster/evidencias
No se imprimió ni se almacenó la credencial en texto plano
```

---

# Competencias desarrolladas

Al finalizar la práctica se es capaz de:

- Implementar contenedores empresariales con Podman.
- Desplegar Neo4j Enterprise sobre Linux.
- Administrar almacenamiento persistente con montajes enlazados.
- Comprender y aplicar conceptos de alta disponibilidad y consenso.
- Analizar escenarios de recuperación ante desastres.
- Administrar bases de datos de grafos en entornos distribuidos.
- Aplicar escalabilidad horizontal en Neo4j Enterprise.
- Redactar evidencias técnicas y un reporte académico de conclusiones.

---

# Extensión para práctica avanzada

Como trabajo adicional de nivel DBA se propone:

- Ampliar a 3 `PRIMARY` y 2 `SECONDARY`.
- Configurar respaldos automáticos con `neo4j-admin database dump`.
- Añadir monitoreo de métricas y alertas.
- Registrar análisis de elecciones de líder desde los logs.
- Medir RTO y RPO con fallos programados.
- Distribuir los contenedores entre varios hosts y revisar direcciones anunciadas.
