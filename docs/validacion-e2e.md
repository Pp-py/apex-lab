# Validación end-to-end

El entorno **se corrió completo el 26/08/2026** y quedó funcionando. Este
documento reemplaza a la lista de pendientes: registra qué se verificó, con qué
método, y los siete bugs que la corrida destapó.

Entorno de la corrida: Docker 29.7.2 sobre WSL2 (Ubuntu 24.04), ext4.

El **03/09/2026 se repitió sobre la base 23.26.3** y volvió a pasar completa;
está registrado en [Revalidación sobre 23.26.3](#revalidación-sobre-23263), y el
26/12/2026 [sobre la 23.26.4](#revalidación-sobre-23264). El
**25/09/2026 se rehizo entera desde cero en un sandbox** —clon limpio, build
completo, volumen nuevo— para probar de paso `doctor.sh` y el round-trip de
APEXlang: [Corrida desde cero del 25/09/2026](#corrida-desde-cero-del-25092026).

La **corrida de referencia hoy es la del 27/09/2026**, y es la única que no la
hizo quien escribió el repo: la ejecutó alguien sin conocimiento del proyecto,
guiado solo por el README. Es la que cita el README y la que destapó lo que las
otras tres tapaban:
[Evaluación a ciegas del 27/09/2026](#evaluación-a-ciegas-del-27092026).

## Resultado

| Punto | Estado | Cómo se verificó |
|---|---|---|
| Build completo | ✅ `RC_FINAL=0` en 6 m 58 s | `./build.sh` desde cero, imagen y volúmenes borrados |
| SHA256 de APEX | ✅ fijado y validado | 2ª corrida imprime `SHA256 verificado` |
| Engine de APEX | ✅ `26.1.0 VALID`, 0 objetos inválidos | `dba_registry` + `dba_objects` |
| Usuarios REST | ✅ los tres `OPEN` | `APEX_LISTENER`, `APEX_REST_PUBLIC_USER`, `APEX_PUBLIC_USER` |
| ORDS | ✅ conecta e instala su esquema | `docker compose logs ords` |
| APEX Builder | ✅ HTTP 302 al sign-in tras 45 s | `curl /ords/apex` |
| Estáticos `/i/` | ✅ CSS, JS e iconos con 200 y content-type correcto | `curl /i/apex_ui/css/Core.min.css` → `200 text/css` |
| ACLs del engine | ✅ otorgadas a `APEX_260100` y `APEX_REST_PUBLIC_USER` | `dba_host_aces` |
| ACL de esquema de app | ✅ receta verificada | sin ACL falla, con ACL `status=200` |
| SMTP → Mailpit | ✅ correo real capturado | `APEX_MAIL.send` → cola → job → API de Mailpit (ojo: el job corre cada 5 min, ver [trampas](#dos-trampas-al-verificar-no-del-entorno)) |
| Idempotencia del SQL | ✅ 2 pasadas seguidas `rc=0` | rama `create_user` y rama `edit_user` |
| `sync_env()` | ✅ genera y detecta deriva | 1ª corrida genera `.env`, 2ª valida |

## Números medidos (los documentados estaban muy lejos)

| | Decía | Es |
|---|---|---|
| Build | ~30 min | **6 m 58 s** |
| Imagen | ~7 GB | **16,3 GB** (base 11,6 + capa 4,7) |
| Primer `up` | "tarda muchísimo" | **9 s**, volumen de 4,5 GB |

## Revalidación sobre 23.26.3

El 03/09/2026 se subió la base a `gvenzl/oracle-free:23.26.3-full-faststart` y se
rehorneó. Mismo entorno (Docker 29.7.2 sobre WSL2, Ubuntu 24.04). **La corrida
pasó completa y no destapó ningún bug nuevo**: ninguno de los siete de arriba
volvió.

| Punto | Estado |
|---|---|
| Build | ✅ `exit 0` en 14 m 52 s |
| Imagen | ✅ `apex-lab:db23.26.3-apex26.1`, 16,3 GB |
| BD | ✅ `23.26.3.0.0` (`v$version`) |
| `dba_registry` | ✅ todo `VALID`; RAC en `OPTION OFF` |
| Engine de APEX | ✅ `26.1.0 VALID`, 0 objetos inválidos |
| Builder | ✅ HTTP 302 al sign-in |
| Estáticos `/i/` | ✅ CSS `200 text/css` (667 KB), JS `200 text/javascript` |
| ACLs del engine | ✅ `APEX_260100` y `APEX_REST_PUBLIC_USER`, CONNECT + RESOLVE |
| SMTP → Mailpit | ✅ correo real capturado |
| `up -d` con volumen nuevo | ✅ 13,6 s |

Los **14 m 52 s no se comparan con los 6 m 58 s** de la primera corrida: acá
entró el `docker pull` de una base nueva (2,6 GiB comprimidos, ~11,6 GB
extraídos), que en la corrida original ya estaba local.

Subir la base **obliga a `down -v`**. El volumen conserva los datafiles de la
versión anterior, y como el faststart solo los copia cuando el volumen está
vacío, un `down` común deja binarios nuevos sobre datafiles viejos: la base
abre, pero sin el `datapatch` que le corresponde. En un entorno desechable la
respuesta es destruir el volumen; si algún día no lo es, hay que sacar un dump
antes.

### Bug #8: los scripts de `init/` nunca se habían ejecutado

Lo destapó la primera corrida que de verdad los puso a prueba, el 03/09/2026.
**No es un bug de los scripts: era un bug del contrato**, y el repo lo
documentaba al revés en tres lugares (`compose.yml`, `init.example/README.md` y
la sección de trampas de `CLAUDE.md`).

La cadena:

1. El entrypoint corre `container-entrypoint-initdb.d` **solo** dentro de la
   rama "la base no existe", y lo decide con
   `[ -d ${ORACLE_BASE}/oradata/dbconfig/${ORACLE_SID} ]`.
2. Esta imagen sale de un `-faststart` + `docker commit`, así que
   `/opt/oracle/oradata/dbconfig/FREE` **viaja dentro de la imagen**.
3. En el primer `up`, Docker copia ese directorio al volumen recién creado junto
   con los datafiles.
4. El entrypoint lo encuentra, marca `DATABASE_ALREADY_EXISTS=true`, loguea
   `CONTAINER: database already initialized` y saltea `initdb.d`.

O sea: **con esta imagen, `initdb.d` no corre nunca**, ni con un volumen vacío.
El e2e original no lo detectó porque nunca hubo un script ahí: la receta de la
ACL de esquema se verificó ejecutando el SQL a mano.

Arreglado montando `./init` en `container-entrypoint-startdb.d`, que corre en
cada arranque fuera de ese condicional (`DB_SEED_DIR` en `base-profile.sh`).
La contrapartida es que **las semillas tienen que ser idempotentes**; el
beneficio es que editar el `.env` y reiniciar alcanza para que tomen efecto, sin
destruir el volumen.

Verificado después del arreglo: volumen vacío → los tres scripts corren solos y
crean workspace, esquema, usuario y ACL; segundo arranque → los tres reportan
`ya existia`; `APP_PASSWORD` cambiado en el `.env` → la clave del esquema queda
resincronizada y la vieja pasa a dar `ORA-01017`.

Dos detalles del entrypoint que salieron de leerlo:

- Solo ejecuta `*.sh`, `*.sql`, `*.sql.zip` y `*.sql.gz`; el resto lo loguea
  como `ignoring`. Por eso las plantillas de `init.example/` llevan sufijo
  `.example` y quedan inertes hasta que se las renombra.
- **Ejecuta** los `.sh` con bit de ejecución y **sourcea** los que no lo tienen,
  y su rama de sourcing tiene un bug de upstream: le falta un `;`, así que le
  pasa el `echo` siguiente como argumento al script.

### Dos trampas al verificar, no del entorno

- **`apex_mail_queue` filtra por workspace.** En una sesión sin
  `apex_util.set_security_group_id(...)` devuelve 0 filas siempre, así que
  "la cola está vacía" no prueba nada. Con el contexto puesto sí se ve, y ahí
  `MAIL_SEND_ERROR` dice por qué no salió. Ojo también con el nombre de la
  columna: es `MAIL_SUBJ`, no `MAIL_SUBJECT`.
- **`push_queue` NO entrega: encola.** Esto estuvo mal documentado acá hasta el
  25/09/2026, y manda al que verifica por el camino equivocado. Decía que
  bastaba con commitear; no basta. Medido en APEX 26.1: con el `COMMIT` hecho y
  la fila en `apex_mail_queue` **sin error**, Mailpit seguía en `total: 0`.

  Quien entrega es un job del scheduler, `APEX_<ver>.ORACLE_APEX_MAIL_QUEUE`,
  con `FREQ=MINUTELY;BYMINUTE=0,5,10,...;BYSECOND=0`: **cada 5 minutos en
  punto**. Así que un `total: 0` a los pocos segundos de commitear no prueba
  nada, ni en un sentido ni en el otro.

  Para verificar sin esperar, dos caminos, los dos comprobados:

  ```sql
  -- a) forzar el job, EN ESTA sesión. Con use_current_session => FALSE vuelve
  --    a ser asíncrono y no se ve nada.
  BEGIN
    DBMS_SCHEDULER.run_job('APEX_260100.ORACLE_APEX_MAIL_QUEUE',
                           use_current_session => TRUE);
  END;
  /

  -- b) saltear APEX y probar el SMTP a secas. Entrega al instante, y si esto
  --    anda, lo que falla nunca es la red ni la ACL.
  DECLARE
    c UTL_SMTP.connection;
  BEGIN
    c := ... UTL_SMTP.open_connection('mail', 1025, c) ...
  END;
  /
  ```

  El corolario práctico: **si querés saber si el SMTP del entorno funciona, usá
  (b)**. `apex_mail` mete en el medio una cola y un job, y los dos pueden hacer
  parecer roto algo que anda.


## Revalidación sobre 23.26.4

El 26/12/2026 se subió la base a `gvenzl/oracle-free:23.26.4-full-faststart`, con
APEX 26.2 y ORDS 26.3.0. Sin bugs nuevos.

| Punto | Estado |
|---|---|
| Build | ✅ `exit 0`, imagen `apex-lab:db23.26.4-apex26.2`, 16,5 GB |
| BD | ✅ `23.26.4.0.0` (`v$instance`) |
| `./doctor.sh` | ✅ 31 OK, 0 WARN, 0 FAIL, 0 SKIP |
| `./scripts/apex-roundtrip.sh` | ✅ PASS completo |

Esta vez el volumen **no** estaba vacío, así que además se probó conservar el
trabajo a través del `down -v`: Data Pump del esquema de la app, `apex export` de
cada aplicación, y restauración sobre la base nueva, comparando conteos y
componentes antes y después. Dos cosas que conviene saber:

- **No usar `-expOriginalIds` para un respaldo.** Exporta la identidad de
  *origen* de la app, no la actual: una app importada con otro ID vuelve con el
  alias viejo, y sin ningún aviso.
- **Ensayar la restauración antes del `down -v`**, en un contenedor aparte con la
  imagen nueva. Así se vio lo anterior con la base original todavía intacta.

## Corrida desde cero del 25/09/2026

Se repitió el camino completo **en un sandbox aislado**, para probar lo que
recibe alguien que clona el repo hoy: `git clone` desde el remoto (no el árbol
de trabajo, que oculta las divergencias del índice), `./build.sh` entero con
descarga real de APEX, stack con volumen nuevo, y encima de eso las dos
herramientas nuevas. Imagen bajo un tag propio y puertos separados, para no
tocar nada del entorno de trabajo.

| Punto | Resultado |
|---|---|
| Build completo | ✅ `exit 0` en **10 m 34 s**, SHA256 verificado, imagen 16,3 GB |
| Siembra de `init/` | ✅ las tres semillas con el sufijo `.example` quitado y `+x` |
| `doctor.sh --static` sobre el clon virgen | ✅ 8 OK, 9 SKIP, 0 FAIL, `exit 0` |
| `doctor.sh` tras el build | ✅ **29 OK, 0 WARN, 0 FAIL, 0 SKIP** |
| Roturas provocadas, estáticas | ✅ 15/15 detectadas con el estado correcto |
| Roturas provocadas, de runtime | ✅ 6/6 |
| `apex-roundtrip.sh` | ✅ PASS, idempotente, y cada código de salida provocado |
| Modo proyecto (receta del README) | ✅ 22 OK / 7 SKIP / 0 FAIL + round-trip PASS |

Los **10 m 34 s** no se comparan con los 6 m 58 s de la primera corrida ni con
los 14 m 52 s de la segunda: acá la imagen base ya estaba local pero el zip de
APEX se descargó de nuevo (326 MB).

### Dos bugs que destapó, los dos de las herramientas nuevas

1. **`--id <otro>` del round-trip era una puerta de un solo sentido.** APEX
   exige alias único por workspace y **renombra solo, sin avisar**, el que ya
   esté tomado: importar la app 9001 con el alias de la 9000 la dejó como
   `APEXLAB-ROUNDTRIP9001` y `apex import` contestó `Import successful.` igual.
   Como el alias era el marcador de propiedad, la corrida siguiente no
   reconocía su propia app y la rechazaba — justo en la salida de emergencia
   que el propio script recomienda. Arreglado metiendo el ID en el alias
   (`APEXLAB-RT-<id>`) y comparando la pertenencia por prefijo.

2. **La receta de "Un proyecto nuevo" no copiaba `scripts/apex-roundtrip.sh`.**
   El proyecto derivado se llevaba `scripts/lib/roundtrip.sh` y no el
   ejecutable que la usa.

### Tres hallazgos que resultaron ser del método, no del entorno

Van acá por la misma razón que las "dos trampas al verificar" de más abajo: al
que repita esto le van a pasar.

- **`mailpit-http` reporta `[SKIP]`, no `[FAIL]`, con el servicio caído**, y es
  deliberado: `containers-health` ya nombra la causa, y los chequeos HTTP no
  apilan un segundo fallo por lo mismo. Vale igual para `builder-http` y
  `ords-statics-http`.
- **Un fixture de `sql-ascii` con una palabra sin tilde no prueba nada.** El
  chequeo dio `[OK]` porque el texto era ASCII de verdad.
- **`DBMS_NETWORK_ACL_ADMIN.revoke_privilege` no existe en 23c**: da
  `PLS-00302`. La API es `remove_host_ace`. El `revoke` nunca corrió y `app-acl`
  reportaba `[OK]` con razón; se descubrió recién al dejar de mandar la salida
  del bloque PL/SQL a `/dev/null`.

Y **corrigió un error de este mismo documento**: la nota de `push_queue` decía
que bastaba con commitear para que el correo saliera. No basta —entrega un job
del scheduler, cada 5 minutos— y seguir esa nota lleva a concluir que el SMTP
está roto cuando funciona. Está reescrita en
[Dos trampas al verificar](#dos-trampas-al-verificar-no-del-entorno).

## Evaluación a ciegas del 27/09/2026

La diferencia con las tres corridas anteriores no es el método sino **quién la
hizo**: alguien sin ningún conocimiento del proyecto, guiado **solo por el
README** y los documentos que el README enlaza, sin acceso a `CLAUDE.md` —que
es donde están escritas todas las trampas—. Clonó, construyó y levantó todo
desde cero en una máquina que ya tenía otro stack corriendo.

| Etapa | Resultado |
|---|---|
| `./build.sh` | ✅ 6 m 56 s, `exit 0`, imagen de 16,3 GB |
| `docker compose up -d` | ✅ 17 s |
| `./doctor.sh` | ✅ 0 `FAIL` |
| Round-trip APEXlang | ✅ PASS con la app generada (22 s) y con un export real (19 s) |
| Proyecto derivado | ✅ PASS, `up` en 16 s sin rebuild |

### Lo que encontró, y por qué se nos había escapado

**Dos clones en la misma máquina se pisan en silencio**, por dos caminos, y
ninguno emite un error:

1. **El nombre de la imagen es global al demonio de Docker.** Sale de
   `versions.env` y no se aísla por proyecto: el `docker commit` del segundo
   clon re-etiqueta la imagen del primero, y los contenedores que ya corrían
   sobre ella quedan apuntando a un ID que ya nadie nombra. «Un proyecto nuevo»
   aísla compose, puertos y nombre de proyecto, pero **da por sentado que todos
   los proyectos comparten la imagen**: no contempla dos builds independientes.
2. **El `COMPOSE_PROJECT_NAME` por defecto es el mismo en todos los clones**, y
   `compose.yml` arma los nombres de contenedor con él. En un host donde ya
   corre otro clon, el `.env` recién generado ya apunta al stack ajeno por
   nombre, antes de tocar `docker compose`. Un `down -v` desde ahí le borra la
   base al otro proyecto.

**Por qué ninguna corrida anterior lo vio: todas lo enmascaraban.** Quien
prueba su propio repo aísla por prudencia el tag y el nombre de proyecto —es lo
que hicieron las corridas del 25/09 y las de este documento—, y esa prudencia
tapa exactamente el bug. El evaluador no tenía por qué ser prudente: hizo lo
que hace cualquiera, y lo vio de frente. Lo dedujo comparando `docker images`
contra `versions.env` **antes** de construir, no porque el repo se lo dijera.

Vigilados desde entonces por `project-collision` y por una guarda en `build.sh`
que aborta antes de los siete minutos de build.

### Tres errores del README que el mismo recorrido destapó

- Decía «30 chequeos» en tres lugares y «los 29» en otro.
- Decía que en modo proyecto se saltean «seis» chequeos. Son siete.
- El comando de «Apps exportadas» hardcodeaba el contenedor `apexlab-ords`. El
  nombre sale de `COMPOSE_PROJECT_NAME`: copiado tal cual en un host con otro
  clon corriendo, el export se hacía **contra el ORDS ajeno**. El evaluador se
  dio cuenta y no lo ejecutó.

Y una omisión que le costó tiempo: **`docker compose up -d` vuelve antes de que
el Builder atienda.** El `up` tarda segundos, pero ORDS necesita entre 20 s y un
minuto más; sin saberlo, el `doctor.sh` siguiente da `[SKIP]` en dos chequeos y
el entorno parece a medio arrancar.

### Una lección sobre el método, no sobre el repo

Durante la corrida se le avisó que su `build.sh` había muerto por SIGTERM. Era
falso: `build.sh` hace `docker stop` antes del `docker commit`, y un
`docker stop` **produce exit 143**. Es el camino exitoso, a propósito. El
evaluador investigó, contradijo el aviso con evidencia —su log completo, el
`exit 0`, la imagen ya creada— y decidió no repetir siete minutos de build.
Tenía razón. **Un exit 143 en el contenedor de build es normal**, y conviene
recordarlo antes de diagnosticar un build fallido que no falló.

## Bugs que la corrida destapó

Ninguno era detectable sin ejecutar. Los seis primeros abortaban o degradaban el
build; el séptimo desinformaba.

1. **`SP2-0606: Cannot create SPOOL file`** — `docker cp` preserva el uid/gid
   *numérico del host* (1000), que dentro del contenedor no le corresponde a
   nadie: el runtime es `oracle` (54321). `apexins.sql` spoolea en el cwd y moría
   a los 2 s. → `chown` al uid runtime, resuelto dinámicamente.

2. **`ORA-01741: illegal zero-length identifier`** — `apex_rest_config.sql` no
   acepta contraseñas como parámetros posicionales; su cabecera dice *"You will
   be prompted"*. Los argumentos se ignoraban, el prompt se comía el EOF del
   heredoc y los usuarios quedaban con contraseña vacía. → dos líneas por stdin.

3. **`PLS-00306` en `EDIT_USER`** — asimetría de la API de Oracle:
   `CREATE_USER` recibe `P_DEVELOPER_PRIVS`, `EDIT_USER` recibe
   `P_DEVELOPER_ROLES`. Como PL/SQL compila el bloque entero antes de ejecutarlo,
   reventaba incluso en un build limpio donde esa rama nunca corre.

4. **`ORA-20987` en `ACCOUNT_LIFETIME_DAYS`** — APEX 26.1 valida contra
   `[1-9][0-9]{0,3}`: el `'0'` que uno espera para "nunca" **no existe**. Abortaba
   el bloque y dejaba SMTP y las ACLs sin aplicar. → `9999`.

5. **`SP2-0552: Bind variable "1" not declared`** — `utlrp.sql` llama a
   `@@utlprp.sql 0` y `utlprp.sql` lee el argumento con `&&1`; el `SET DEFINE OFF`
   del header lo rompía. Peor: los errores `SP2-` **no** disparan
   `WHENEVER SQLERROR`, así que la recompilación se salteaba en silencio.

6. **`DBMS_OUTPUT` descartado** — `ALTER SESSION SET CONTAINER` descarta el
   buffer de DBMS_OUTPUT del lado del servidor. Activar `SERVEROUTPUT` *antes*
   del `ALTER SESSION` no sirve, y lo traicionero es que `SHOW SERVEROUTPUT`
   sigue respondiendo `ON`: no hay forma de notarlo salvo que falten las líneas.
   → entrar a la PDB y recién ahí activarlo.

7. **`docker commit --change "LABEL k=v con espacios"`** — el `--change` se
   parsea como línea de Dockerfile y parte por espacios. Fallaba con
   `Syntax error - can't find = in "Database"`, nombrando la segunda palabra del
   valor sin decir qué label era. → comillas internas.

## Detalles que corrigen la documentación

- **El error de ACL faltante es `ORA-29273: HTTP request failed`**, no
  `ORA-24247` a secas: el 24247 viene anidado y `SQLERRM` suele mostrar solo el
  primero. Si ves un 29273 contra un host que responde, sospechá de la ACL.
- **`docker image inspect --format '{{.Size}}'` no es el tamaño en disco** con el
  image store de containerd: devuelve ~3 GB para una imagen de 16 GB.

## Lo que sigue sin ejercitarse

**El perfil `oracle` de `scripts/base-profile.sh`.** Es el plan B (imagen oficial
de Oracle) y nunca se corrió. `build.sh` ahora valida que perfil e imagen sean de
la misma familia, pero el camino completo está sin probar: esperá ajustar
detalles, sobre todo el healthcheck y si la imagen crea la base en el primer
arranque en vez de traerla hecha.

Al migrar hay que actualizar además los ejemplos del README: `createAppUser` y
`resetPassword` son de la imagen `gvenzl` y no existen en la oficial.

## Cómo repetir la validación

```bash
./build.sh && docker compose up -d
./doctor.sh                      # 29 chequeos
./scripts/apex-roundtrip.sh      # APEXlang -> import -> app corriendo
```

**Los tres primeros puntos de esta lista eran manuales hasta que `doctor.sh`
existió**, y hoy los cubre él: los estáticos del Builder (`ords-statics-http`),
Mailpit (`mailpit-http`) y la ACL de un esquema propio (`app-acl`). No los
repitas a mano; si el doctor sale 0, están.

Lo que **ninguna** de las dos herramientas cubre, y sigue mirándose a ojo:

1. Que los `DBMS_OUTPUT` del build aparezcan: `Cuenta ADMIN creada.`,
   `Esquema de APEX detectado: APEX_...`, `APEX instalado y validado correctamente.`
   Si el build es mudo, el bug 6 volvió. Es del build, no del entorno ya
   levantado, así que ningún chequeo posterior lo ve.
2. Que el Builder cargue **con estilos en el navegador**. `ords-statics-http`
   comprueba que ORDS sirve el CSS con su content-type, que es lo que falla en
   la práctica, pero no que la página se vea bien.

La receta de la ACL para un esquema propio está en
[`init.example/README.md`](../init.example/README.md) — `init/` no se versiona,
así que en un clon recién hecho solo existe la plantilla.
