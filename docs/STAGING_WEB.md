# HTTPS staging storefront

Serve the connected Web artifact at the root of one approved staging HTTPS hostname. It connects directly to the existing Supabase staging project. The v1.1.0 artifact supports cash checkout and Web account recovery. Razorpay and push acceptance need a provider-enabled build and matching staging configuration. [Release assets](https://github.com/Ankit1433/MamadevBakery/tree/release-1.1.0-assets) · [Provider setup](DEPLOYMENT.md)

## One-time inputs

- The staging hostname and permission to serve the staging storefront at that address.
- An approved existing Docker host with permission to start the loopback service and configure its HTTPS reverse proxy. The example uses Caddy on that host. The operator needs DNS access and permission to open TCP 80 and 443 for a public certificate. Keep the Nginx port on loopback.
- Access to the existing Supabase staging project's Auth settings. For email acceptance, use the approved staging sender and SMTP credentials entered privately in Supabase, and a disposable inbox the tester can open.

An approved existing static host can serve the same ZIP contents directly. Use root hosting, HTTPS, the existing Web security headers, and cache revalidation for HTML, the manifest, bootstrap, and service workers. The Docker and Caddy commands below are for a host you manage.

## Start the static service

In a fresh checkout of the reviewed `work` branch on the existing host, download the connected ZIP and check it against the published SHA-256. Extract it into a fresh `build/web` directory. `index.html`, `manifest.json` and `flutter_bootstrap.js` should be directly inside the directory. The `prebuilt` stage packages those files with the existing unprivileged Nginx configuration. [Release assets and checksums](https://github.com/Ankit1433/MamadevBakery/tree/release-1.1.0-assets)

```sh
export BAKERY_WEB_VERSION=1.1.0
test ! -e build/web && mkdir -p build/web && \
  unzip -q /path/to/MamadevBakery-Staging-Web-1.1.0.zip -d build/web
test -f build/web/index.html && test -f build/web/manifest.json
docker compose -p mamadev-staging -f deploy/staging.compose.yml up -d --build --wait
curl --fail http://127.0.0.1:3000/healthz
```

Preserve the current application image until the replacement passes acceptance. If port 3000 is occupied, set `BAKERY_LOOPBACK_PORT` and use the same port in the reverse proxy.

## Enable HTTPS and configure Auth

Point the staging DNS record to the existing host. Add the site block from [the Caddy example](../deploy/staging.Caddyfile.example) to the active Caddyfile and replace `staging.example.com` with the approved hostname. Validate the combined Caddyfile and reload using the host's service manager. Caddy terminates HTTPS and forwards requests to the local Nginx service. The query stays in the browser URL so Flutter can read the Auth callback, while the static upstream receives just the path. Keep access logs disabled for this site or redact Auth callback queries in the hosting platform's logs.

In **Supabase → Authentication → URL Configuration**, set **Site URL** to `https://staging.example.com/`. Add the exact recovery redirect `https://staging.example.com/#/profile?reset-password=true` to **Redirect URLs**, substituting the approved hostname in both values. Sign-up uses the Site URL. The Web recovery form constructs its redirect from the loaded origin and path. The release serves at `/`, and Flutter handles `/profile` in the browser fragment. Open the recovery email in the same browser profile that requested it so the PKCE verifier is available. Add no wildcard redirect for staging. [Auth and staff setup](DEPLOYMENT.md#auth-and-staff-setup)

## Acceptance checks

```sh
staging_origin=https://staging.example.com
curl --fail --silent --show-error "$staging_origin/healthz"
curl --fail --silent --show-error --head "$staging_origin/manifest.json"
curl --fail --silent --show-error --head "$staging_origin/flutter_bootstrap.js"
curl --fail --silent --show-error --head "$staging_origin/bakery-worker.js"
```

Verify browser-trusted TLS, the HTTP-to-HTTPS redirect, and cache revalidation headers. Open the storefront in a fresh browser context, install the PWA where supported, and check that its offline shell loads. For Auth acceptance, register a disposable staging customer, open the confirmation email, sign in, then request and complete password recovery in the same browser profile. Verify sign-in with the new password. Record the result and time without capturing the callback URL, email token, password, or SMTP credentials. [Staging acceptance report](ACCEPTANCE.md)

To restore a verified previous static release, set `BAKERY_WEB_VERSION` to its existing local image tag and run the same Compose command with `--no-build` in place of `--build`. Keep the approved staging origin and recheck health, the PWA assets, and Auth before resuming acceptance. [Rollback guidance](DEPLOYMENT.md#changes-and-rollback)
