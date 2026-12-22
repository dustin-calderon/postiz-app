# Deuda técnica

Lo que se sabe pendiente en `custom/postiz-dc` y se ha decidido no resolver todavía. Cada entrada dice por qué se aplaza, qué la haría urgente y cómo se cierra. Al cerrarla se borra de aquí: el commit que la resuelve es su registro.

**Contexto común a todas.** Postiz se publica en `https://postiz.dustincalderon.com` detrás de Cloudflare Access, con el registro cerrado (`DISABLE_REGISTRATION=true`). Las rutas que quedan fuera de Access, y por qué, son las `rutas_abiertas` de su entrada en `Instalar-Home-Server/server/config/apps-publicas.json`, que `check-exposicion.py` compara con Cloudflare cada noche. De ellas, la única que llega al backend es `/api/public/v1`, y exige la API key de la organización (`PublicAuthMiddleware`).

El contenedor solo publica nginx, en `127.0.0.1:4007`. Todo lo de abajo se ha juzgado con ese montaje: si cambia, cambia el juicio. Se comprueba así:

```bash
for p in '/_next/image?url=%2Ffavicon.ico&w=64&q=75' /api/auth/can-register /api/enterprise/create-user /api/public/stream; do
  curl -s -o /dev/null -w "$p %{http_code} %{redirect_url}\n" "https://postiz.dustincalderon.com$p"; done
# las cuatro: 302 a cloudflareaccess.com
curl -s -o /dev/null -w '%{http_code}\n' https://postiz.dustincalderon.com/api/public/v1/is-connected
# 401: llega al backend y pide la API key
```

---

## Credenciales generadas con `Math.random`: no se rotan, decisión de Dustin

**Qué pasa.** Hasta `8fb61ee4` (arreglo portado de PSA-2026-TD98KY) las API keys de organización salían de `Math.random`. `POST /api/public/t` estuvo abierto sin login y devuelve en la cookie `track` diez salidas de ese mismo generador por petición. Con suficientes, se reconstruye el estado del generador y, como es invertible, también sus salidas anteriores: quien las recogiera mientras vivía el proceso que creó una clave podía calcularla. No se puede acotar cuánto vivieron esos procesos ni desde cuándo `/t` era alcanzable, así que no se puede demostrar que nadie lo hiciera. Las tres claves vivas (Test y dos de CITEM) son de antes del arreglo; las nuevas ya salen de `crypto`, y `/t` pide Access.

**Decisión.** Dustin decidió mantenerlas: acepta ese riesgo. **No se vuelve a proponer rotarlas** salvo por lo de abajo.

**Qué la reabre.** Un post, un canal conectado o una llamada a `/api/public/v1` que nadie reconozca. Entonces se rotan: pantalla de API pública de cada organización (`POST /user/api-key/rotate`) y la nueva de CITEM en su credencial de n8n.

---

## Dependencias críticas que se despliegan y solo se arreglan saltando de versión mayor

**Qué pasa.** Dependabot y trivy señalan dos críticas de ejecución que no tienen arreglo dentro de la versión mayor que se usa:

| Paquete | Aviso | Quién lo trae | Arreglo |
|---|---|---|---|
| `tar` 6.x | GHSA-23hp-3jrh-7fpw / CVE-2026-59873 | `@mapbox/node-pre-gyp`, vía `bcrypt` y `canvas` | solo en `tar` 7 |
| `happy-dom` 15.x | GHSA-37j7-fg3j-429f / CVE-2025-61927 | `@wyw-in-js/transform`, vía `@pigment-css/react` | solo en `happy-dom` 20 |

**Por qué no se arreglan con un override.** Forzar una versión mayor por debajo de quien la pide rompe su API sin aviso, y aquí no hay prueba que lo detectara antes de producción.

**Por qué no son alcanzables** (se despliegan, pero nada les llega):

- `tar` solo lo usa `node-pre-gyp` para desempaquetar binarios nativos durante `pnpm install`. En ejecución, `bcrypt` solo le pide la ruta del binario ya instalado. Esto tiene que imprimir `false`:
  `docker exec -w /app/apps/backend postiz node -e 'require("bcrypt"); console.log(Object.keys(require.cache).some(k => /node_modules\/tar\//.test(k)))'`
- `happy-dom` lo usa `@wyw-in-js/transform` para evaluar el CSS-in-JS de `@pigment-css` durante `next build`, sobre nuestro propio código. Esto no tiene que imprimir nada:
  `docker exec postiz sh -c 'grep -rl happy-dom /app/apps/frontend/.next/server /app/apps/backend/dist /app/apps/orchestrator/dist'`

En Dependabot, sus avisos (críticos, altos y medios) están descartados como `tolerable_risk` con este motivo. En trivy, aceptadas en `vulnerabilidades-aceptadas.json` (Instalar-Home-Server) atadas al aviso, al paquete, a su versión y a las rutas donde está en la imagen: un build nuevo con eso igual no las vuelve a sacar; una versión distinta o una copia en otra ruta, sí. Cada veredicto lleva estas comprobaciones como su `prueba`, y `check-imagenes-publicas.py` la repite cada noche contra el contenedor: si da otra cosa, avisa al bus.

**Qué la vuelve urgente.** Que algo en ejecución empiece a cargar `tar` o `happy-dom` (una importación de archivos, un renderizado de HTML en el servidor) —lo detecta la prueba nocturna de arriba—, o un aviso nuevo sobre ellos que no necesite ese camino.

**Cómo se cierra.** Cuando quien los trae suba de mayor (`node-pre-gyp` 2 usa `tar` 7; `@wyw-in-js/transform` 2.5 usa `happy-dom` 20), o con la imagen de producción de la entrada siguiente.

---

## Mastra no puede preparar su almacén: `mastra_ai_spans` agotó las 1600 columnas

**Qué pasa.** En cada arranque del backend, `@mastra/pg` añade a sus tablas las columnas que le faltan, y el siguiente `prisma db push --accept-data-loss` borra las que no están en `schema.prisma`. Postgres cuenta también las columnas borradas para su límite de 1600 por tabla, así que `mastra_ai_spans` se llenó y `PostgresStore.init()` falla con `tables can have at most 1600 columns`. `@mastra/core` espera a ese `init` antes de cada llamada al almacén, así que lo que se queda sin almacén es el agente de IA. `mastra_scorers` acumula columnas borradas por lo mismo.

**Cómo se comprueba** (columnas gastadas y, de ellas, borradas):

```bash
docker exec -i postiz-postgres sh -c 'psql -U $POSTGRES_USER -d $POSTGRES_DB -At' <<< "select attrelid::regclass, count(*), count(*) filter (where attisdropped) from pg_attribute where attnum > 0 and attrelid in (select oid from pg_class where relkind = 'r' and relname like 'mastra%') group by 1 order by 2 desc"
```

**Qué la vuelve urgente.** Que se vaya a usar el agente de IA de Postiz.

**Cómo se cierra.** Que cada tabla tenga un solo dueño: Mastra en su propio esquema de Postgres (`schemaName` de `PostgresStore`) y los modelos `mastra_*` fuera de `schema.prisma`. La tabla llena se recrea: borrar columnas no devuelve el hueco.

---

## La imagen de producción lleva herramientas de desarrollo que no ejecuta

**Qué pasa.** `Dockerfile.dev` hace un `pnpm install` completo con devDependencies, instala `pnpm` y `pm2` con npm y compila dentro de la imagen. Además, `next` deja la caché de Turbopack en `apps/frontend/.next/cache`. Por eso trivy encuentra críticas en código que no se ejecuta: el runtime de Go dentro de `esbuild` y el `tar` que traen npm y pnpm. En ejecución solo corren `next-server`, el backend, el orchestrator, pm2 y pnpm, todos procesos de node, y nginx. Esto tiene que listar solo `node`, `nginx` y la shell del propio comando (`dash`, `sort`), nunca `esbuild`:
`docker exec postiz sh -c 'for p in /proc/[0-9]*; do readlink $p/exe; done 2>/dev/null | sort -u'`
pnpm solo lanza los scripts de arranque, y lo único que baja (`pnpm dlx prisma`) viene del registro de npm por TLS. La lista, con el motivo y la prueba de cada una, está en `vulnerabilidades-aceptadas.json`; la prueba del veredicto de `esbuild` comprueba lo mismo que la de los procesos: que ninguno sea `esbuild`.

**Por qué se aplaza.** Pasar a una imagen de varias etapas (compilar en una y copiar a otra solo lo que se ejecuta) cambia el arranque (`pm2-run`, `prisma db push`, nginx) y exige probarlo a fondo.

**El coste de no hacerlo.** La imagen arrastra devDependencies, herramientas de build y críticas aceptadas en código que no se ejecuta. Mientras sus paquetes no cambien de versión ni de sitio, `check-imagenes-publicas.py` calla; cuando cambien, o cuando la prueba de un veredicto deje de dar lo que dice, el escáner lo manda al bus y el triage del Beelink lo juzga (`revalidar-veredictos.prompt.md` en Instalar-Home-Server).

**Qué la vuelve urgente.** Que la lista crezca, o que un hallazgo cambie de versión y ya no se pueda volver a aceptar con las mismas comprobaciones.

**Cómo se cierra.** Un `Dockerfile` de producción sin devDependencies ni herramientas de build, construido por `build.sh`, y el escáner de imágenes sin esos hallazgos.

---

## El lint de la raíz no pasa sobre el código existente

**Qué pasa.** La configuración carga (ESLint 9), pero `npx eslint apps libraries`, desde la raíz, sale con errores de código que ya existía. Casi todos son reglas de React Compiler que `eslint-plugin-react-hooks` 7 trae como error dentro de `next/core-web-vitals`. Además:

- `apps/frontend/public/f.js` es un bundle estático, y nada lo excluye del lint.
- `usePageVisibility` (`libraries/react-shared-libraries/src/helpers/use.is.visible.tsx`) no lo usa nadie. Incumple `rules-of-hooks`, y su limpieza no quita los listeners de `blur` y `focus`.
- La raíz declara devDependencies de lint que `eslint.config.mjs` no importa (`@typescript-eslint/*` 7, `eslint-plugin-react`, `eslint-plugin-react-hooks` 4, `eslint-plugin-import`, `eslint-plugin-jsx-a11y`). ESLint 9 ignora `libraries/nestjs-libraries/.eslintrc.json` y `libraries/react-shared-libraries/.eslintrc.json`.

**Qué la vuelve urgente.** Que el lint tenga que hacer de puerta (CI, o antes de desplegar). Hoy no puede.

**Cómo se cierra.** Borrar `usePageVisibility`, excluir `apps/frontend/public/` y decidir si las reglas de React Compiler son error o aviso. Luego, limpiar las devDependencies y los `.eslintrc.json` que sobran, y arreglar lo que quede hasta que `npx eslint apps libraries` salga con 0.

---

## Restos en la base de Postiz: un nombre de canal viejo y dos organizaciones vacías

**Qué pasa.** La integración de Instagram de CITEM ([NOTION_SCHEMA §2.1](architecture/CONTENT_PIPELINE_NOTION_SCHEMA.md)) se llama en Postiz «CITEM Conservatorio Iberoamericano de Teatro Musical», un nombre retirado del ecosistema: la cuenta real es `citem.teatromusical` · «CITEM - Ecosistema Digital de Teatro Musical». Postiz cachea el nombre al conectar la integración y no lo refresca, así que lo arrastra cualquier informe o `post.txt` del archivo en Drive. Además, `Organization` tiene tres filas: la del pipeline (`CITEM`, `30c506a6…`, con las integraciones de Instagram y TikTok) y dos sin contenido (`CITEM`, `8019c9c4…`, y `Test`, `4d1bbcd5…`), cada una con su API key viva.

**Por qué se aplaza.** Nada del pipeline depende de ello: publica por el id de la integración y con la API key de `30c506a6…`.

**Qué la vuelve urgente.** Que un informe con el nombre viejo llegue a alguien de fuera, o lo que reabre la entrada de las credenciales de `Math.random`.

**Cómo se cierra.** El nombre, reconectando la integración de Instagram de CITEM desde la UI de Postiz (no editando la base). Las dos organizaciones, retirándolas después de comprobar que no tienen posts, medios ni integraciones.

---

## Rutas de facturación sin política de admin (arreglo de arriba #2421, no portado)

**Qué pasa.** En v2.26.0, arriba (`8cee785e`) pone `@CheckPolicies([AuthorizationActions.Create, Sections.ADMIN])` en las rutas de `billing.controller.ts` (cancelar, cambiar de plan, acabar la prueba, reembolsos): cualquier miembro de una organización podía llamarlas. Aquí tampoco la llevan.

**Por qué no se porta.** Aquí no cambiaría nada: sin `STRIPE_PUBLISHABLE_KEY`, `PermissionsService.check` concede todas las políticas (`ADMIN` solo a los roles `ADMIN` y `SUPERADMIN` desde `5b91d7bb`, portado en la revisión de v2.27.0), y sin `STRIPE_SECRET_KEY` esas rutas no tienen proveedor de pago al que llamar. Las dos van vacías en producción; esto tiene que imprimir `0`:
`docker exec postiz sh -c 'env | grep -cE "^STRIPE_(SECRET|PUBLISHABLE)_KEY=."'`
Además, el controlador de aquí tiene otra forma (sin `/invoices`, con `/charges`, `/refund-charges`, `/cancel-subscription` y `/add-subscription`, que ya exigen superadmin), y el commit choca en sus seis ficheros.

**Qué la reabre.** Configurar Stripe en Postiz.

**Cómo se cierra.** Al configurar Stripe, la política de admin en cada ruta de `billing.controller.ts` que no exija ya superadmin, y el mensaje de `Sections.ADMIN` en `subscription.exception.ts`.

---

## Discord: publicar en el servidor de otra organización (arreglo de arriba 47fd3c04, v2.26.1, no portado)

**Qué pasa.** GHSA-3v4v-qc6v-4v7c / PSA-2026-XG31KA: el canal de Discord de un post no se comprueba contra el servidor conectado, y como el bot es compartido, un miembro puede hacer que publique en el servidor de otra organización. Aquí el código de `discord.provider.ts` es el vulnerable.

**Por qué no se porta.** No hay bot de Discord: sin `DISCORD_BOT_TOKEN_ID` no se puede conectar ni publicar en Discord. Esto tiene que imprimir `0`:
`docker exec postiz sh -c 'env | grep -cE "^DISCORD_(BOT_TOKEN_ID|CLIENT_ID)=."'`
El commit choca en `discord.provider.ts`.

**Qué la reabre.** Configurar Discord en Postiz.

**Cómo se cierra.** Portar 47fd3c04 a mano antes de poner el bot.

---

## Carrera en los créditos de imágenes de IA (arreglo de arriba 08814581, v2.26.1, no portado)

**Qué pasa.** GHSA-p9hv-vqgm-29jj / PSA-2026-AE19ST: dos peticiones a la vez pueden gastar más créditos de imágenes de IA que los del mes.

**Por qué no se porta.** Aquí no hay límite que saltarse: `media.controller.ts` solo mira los créditos con `STRIPE_PUBLISHABLE_KEY`, que va vacía (la comprobación de la entrada de facturación de arriba). El commit choca en tres de sus cinco ficheros.

**Qué la reabre.** Configurar Stripe en Postiz.

**Cómo se cierra.** Portar 08814581 a la vez que la política de admin de facturación.

---

## Cuatro arreglos de seguridad de v2.26.1 pendientes de portar a mano

**Qué pasa.** La revisión de v2.26.1 (#60, `0d788743`) portó seis avisos y dejó cuatro arreglos que no entran limpios contra `custom/postiz-dc`. Todos alcanzan solo a miembros de una organización, que llegan tras Access:
- GHSA-x3p8-v79m-6r68, `344b7cc3` + `20fa3491`: XSS en la vista previa del editor por marcado codificado. Choca en `general.preview.component`, las vistas previas de facebook, instagram y youtube, y `reddit.provider.tsx`.
- SSRF, `ad57f595` + `59e9af4c` (aviso GHSA-r29x-2ghr-8wg7, publicado el 10-12): portado casi todo (IPs literales y redirecciones en `ssrf.safe.dispatcher`, autopost, prueba de webhook, Bluesky, MeWe). Faltan dos piezas de `59e9af4c`: el dispatcher en `openai/extract.content.service.ts` (hoy `fetch(url)` a pelo) y los rangos `::ffff:0:…/96` (SIIT) y `64:ff9b:1::/48` (NAT64 local) en `webhook.url.validator.ts` (medido con `git diff 59e9af4c`, 2026-12-19).
- Organización caducada sin aviso, `cb40ba13` + `615bbd6d`: una cookie `showorg` o `impersonate` rancia hacía correr la petición en otra organización. Choca en `auth.middleware.ts`.
- WordPress, `2d0607e3` + `e2e1e42f`: defensa extra en el provider (solo tipos del propio sitio). El aviso ya lo cierra el DTO portado; choca en `wordpress.provider.ts`.

**Por qué sigue aquí.** No es una decisión de no portarlos: chocan con nuestro código y portarlos a mano pide leer cada choque. Están aquí para que no se pierdan al subir `version.revisado` a v2.26.1, que es lo que hace que el aviso semanal deje de nombrarlos.

**Qué la reabre.** Que Access deje de cubrir el editor, o que entre en la organización alguien que no sea de confianza: entonces son urgentes.

**Cómo se cierra.** Portar cada pareja a mano (nuestro código, más su cambio y nada más) en una rama `revision/…` o `triage/…`, y borrar de aquí la línea correspondiente.

## Un canal de credenciales puede quedarse con otro canal del mismo id (parte de `e8e01dfa`, v2.26.2, no portada)

**Qué pasa.** En el connect (`no.auth.integrations.controller.ts`), el canal se guarda casándolo por `organizationId` + `internalId` y nada más. En los proveedores de credenciales, web3 o `externalUrl`, ese id sale de lo que escribe la persona o de un servidor que elige, no de la plataforma, así que puede coincidir con el de un canal de otro proveedor y quedarse con él. Arriba lo cierra comprobando el canal existente antes de guardar (`e8e01dfa`, «feat: security audit»). El resto de ese commit sí está portado.

**Por qué no se porta.** Pide `IntegrationService.getIntegrationByInternalId`, que aquí no existe, y lo alcanza solo un miembro de la organización, tras Access. Los canales vivos son `instagram-standalone` y `tiktok`, que sacan el id de la plataforma.

**Qué la reabre.** Conectar un canal de credenciales, web3 o `externalUrl` (Bluesky, Mastodon, Discord, Telegram, WordPress…), o que entre en la organización alguien que no sea de confianza.

---

## Seguridad de v2.26.3 y v2.26.4 que no se porta todavía (`6e0a37db`, `14ea2c6c`, `3fdc3077`, `b4603555`)

**Qué pasa.** La revisión de v2.26.4 portó a mano la parte de inicio de sesión de `6e0a37db` y `d3eff9ce`, y el XSS de notificaciones (`f1a24b5f`). Queda esto:
- GHSA-39pc-x8qv-w4jh / GHSA-h8jr-3w4r-7c9g, `6e0a37db`: `User.sessionsValidAfter`, para que un reset de contraseña cierre las sesiones y los enlaces de reset anteriores, y sesiones de 365 días. Pide una columna nueva y su migración. Hoy un enlace de reset vale 20 minutos y ya no sirve como sesión, pero puede usarse más de una vez en ese rato, y una sesión robada sigue viva tras un reset.
- GHSA-2wv3-948f-v7p5, `14ea2c6c` + `3fdc3077`; GHSA-w5qh-338p-rrgh y GHSA-r8v7-cg5r-4x8f, `6e0a37db`: tokens OAuth que sobreviven a quien los aprobó, respuestas OAuth anchas y la pantalla de consentimiento enmarcable. Sin apps OAuth: esto tiene que imprimir `0` y `0`:
  `docker exec postiz-postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atc "select count(*) from \"OAuthApp\"" -c "select count(*) from \"OAuthAuthorization\""'`
- `b4603555` (sin aviso): un comentario de post puede leerse o escribirse con el id de un post de otra organización. Lo alcanza solo un miembro, tras Access. Choca en `posts.controller.ts`, `posts.service.ts` y `comments.components.tsx`.
- `6e0a37db`, el resto: `/public/stream` solo de ficheros propios (`isStoredUrl`; la respuesta ya va forzada a `video/mp4` con `nosniff` y CSP sandbox, portado en v2.26.2), `frame-ancestors` en `next.config.js`, `/third-party/function` solo con `@DashboardFunction`, `getUserByEmail` sin comodines de ILIKE, y la validación del alta por correo. Todo tras Access, y el registro está cerrado (`DISABLE_REGISTRATION=true`).

**Qué no aplica, y por qué.** GHSA-7gwf-p463-gr8p (`canSeeApiKey`): no hay ningún superadmin (`select count(*) from "User" where "isSuperAdmin"` da `0`). GHSA-59m3-q338-x82m: la extensión del navegador no se usa. GHSA-j392-hwq8-rhvc y los de facturación de v2.26.4: sin Stripe (la entrada de facturación de arriba).

**Qué la reabre.** Aprobar una app OAuth (los de OAuth pasan a urgentes), abrir el registro, que Access deje de cubrir el editor o que entre en la organización alguien que no sea de confianza.

**Cómo se cierra.** `sessionsValidAfter` con su migración de Prisma, primero; luego `14ea2c6c` + `3fdc3077` antes de aprobar ninguna app OAuth, y `b4603555` a mano. Cada uno se borra de aquí al portarlo.

---

## Subida a R2 sin comprobar clave, id de subida ni organización (partes de `f8251805`, v2.27.0, y `7d7a83b9`, v2.28.0, no portadas)

**Qué pasa.** En v2.27.0, arriba (`f8251805`) exige en `r2.uploader.ts` que cada llamada multipart (`prepareUploadParts`, `listParts`, `completeMultipartUpload`, `abortMultipartUpload`, `signPart`) traiga una clave con la forma que da `createMultipartUpload`, un id de subida y un número de parte válido. Sin eso, una llamada sin id ni parte es un PUT, DELETE o GET suelto de cualquier clave del bucket. Aquí `/media/:endpoint` sigue registrada y ese código es el vulnerable.

En v2.28.0, arriba (`7d7a83b9`) ata además cada subida multipart a la organización que la empezó (la clave se guarda en Redis con la organización, y cada paso la pide) y quita `POST /media/save-media`, que guarda como medio de la organización `CLOUDFLARE_BUCKET_URL/<nombre>` con cualquier nombre de objeto del bucket. Aquí ya rechaza nombres con `/` o `\`, `.` y `..` (`media.controller.ts`), así que no sale del bucket; sigue aceptando cualquier objeto de su raíz. Aquí `save-media` sigue, y lo usa el subidor con Transloadit (`new.uploader.tsx`); `CLOUDFLARE_BUCKET_URL` sí está puesta en producción.

**Por qué no se porta.** No llega a ningún bucket: `STORAGE_PROVIDER=local` y sin credenciales de R2. Esto tiene que imprimir `0`:
`docker exec postiz sh -c 'env | grep -cE "^CLOUDFLARE_(ACCESS_KEY|SECRET_ACCESS_KEY)=."'`
Con almacenamiento local Postiz no escribe en ese bucket, así que `save-media` solo puede apuntar a lo que ya es público por su URL, y sin Transloadit nadie lo llama. Esto tiene que imprimir `0`:
`docker exec postiz sh -c 'env | grep -cE "^(NEXT_PUBLIC_)?TRANSLOADIT[A-Z_]*=."'`
Y las rutas van tras Access, con una sola organización de verdad. Los dos commits chocan en `r2.uploader.ts` y `media.controller.ts`.

**Qué la reabre.** Poner credenciales de R2 en Postiz, pasar `STORAGE_PROVIDER` a `cloudflare`, configurar Transloadit o que entre en Postiz una organización que no sea nuestra.

**Cómo se cierra.** Portar a mano `isUploadKey`, `isUploadId` e `isPartNumber` de `f8251805` y sus comprobaciones en las cinco funciones, y `uploadOwner`/`isOwnUpload` de `7d7a83b9` con `orgId` en `handleR2Upload`, antes de poner las credenciales. `save-media`, antes de configurar Transloadit: o se quita, como arriba, o solo acepta nombres que esa organización acabe de subir.

---

## La limpieza de medios borra cualquier fichero de `/uploads` que un miembro ponga como miniatura (auditoría 2026-12-19)

**Qué pasa.** `POST /api/media/information` guarda `thumbnail` con solo `@IsUrl()` (`save.media.information.dto.ts:10-12`). Al borrar ese medio, la fase 2 de `mediaCleanupWorkflow` llama a `storage.removeFile(media.thumbnail)` (`media.service.ts:237`), y `local.storage.ts:226-229` borra lo que siga a `/uploads` en el pathname, venga de donde venga la URL. Un miembro puede así borrar, a los 7 días, cualquier fichero de `/uploads`: un medio en uso, un avatar u otro de otra organización. El `id` sí se limita a su organización. El valor de la miniatura, no. La fase 1 tiene el mismo defecto, pero con 3650 días de retención no llega a correr. Confirmado contra el código por dos revisores.

**Por qué no se arregla sin decidir.** Las miniaturas se suben con `uploadSimple`, que no deja fila de dueño, y todas las organizaciones comparten el directorio y el host. Validar el host no basta, y mirar si otra fila de `Media` usa la ruta deja fuera los avatares y el contenido de los posts.

**Decisión propuesta.** Que la limpieza borre solo la miniatura que generó el propio Postiz para ese medio. Al guardar la información del medio, el backend acepta `thumbnail` solo si es una subida de esa organización, registrada al subirla. Si eso no es viable, la limpieza deja de borrar miniaturas: el disco que ocupan es pequeño frente al riesgo.

**Qué la reabre.** Hoy hay una sola organización con datos, tras Access: solo un miembro de CITEM puede hacerlo. Pasa a ser urgente si entra en Postiz alguien que no sea de confianza.

---

## `normalizar-media.sh` pide cualquier URL desde el Beelink (auditoría 2026-12-19)

**Qué pasa.** `n8n-ssh-wrapper.sh:73-80` y `normalizar-media.sh:157` solo exigen `http(s)://` y una lista de caracteres. Después, `ffprobe` (:76, que sigue redirecciones) y `curl` (:167) piden la URL desde el host sin mirar el destino. Solo `upload-from-url` (:236) pasa por `ssrfSafeDispatcher`. Con la clave SSH de n8n, que es justo el caso que el wrapper dice cubrir (:9-10), se hace un GET a loopback o a la LAN. Se ve el código de respuesta, y si lo que responde es una imagen o un vídeo, acaba publicado en `/uploads`. No comprobado: si n8n reenvía también enlaces externos pegados a mano en la propiedad Files de Notion.

**Decisión propuesta.** Una lista blanca de hosts (los de las URLs firmadas de Notion, sacados de una ejecución real) en el wrapper y repetida en el script. Además, `curl --proto '=https' --max-redirs 0` y `-protocol_whitelist` en ffprobe y ffmpeg. La excepción de loopback se activa con una variable que solo pone `test_normalizar-media.sh`.

**Por qué no se arregla en la pasada.** Los scripts se instalan a mano en el Beelink: arreglarlos en el repo no cambia lo que corre.

---

## La API key de Postiz y el token de Notion viajan como argumento de `curl` (auditoría 2026-12-19)

**Qué pasa.** `normalizar-media.sh:141` y `:237` pasan `-H "Authorization: $K"`, contra su propio comentario de `:61`. `rotar-token-notion.sh:26` pasa `-H "Authorization: Bearer $1"`, y `test_normalizar-media.sh:45` hace lo mismo con `$K`. Cualquier usuario del host los lee en `ps` o en `/proc/<pid>/cmdline` mientras dura el `curl`. La API key abre `/api/public/v1`, que sale a internet.

**Decisión propuesta.** La cabecera, en un fichero dentro del `mktemp -d` del script (modo 700), y `curl -H @"$D/auth"`. En `rotar-token-notion.sh`, `-H @<(printf 'Authorization: Bearer %s' "$1")`. Con un test de bash con un `curl` falso que falle si la clave aparece en su argv.

**Por qué no se arregla en la pasada.** Igual que el anterior: las copias vivas están en el Beelink y se instalan a mano.
