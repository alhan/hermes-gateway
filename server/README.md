# server

Sample nginx reverse proxy for running the Hermes API server **without**
Tailscale (VPN-less scenario). This is **not** part of the default setup — the
normal path is a direct `http://<tailscale-ip>:8642` connection from the phone.

`nginx-hermes-api.conf` proxies `https://<your-domain>/hermes-api/` to
`127.0.0.1:8642` with the settings SSE needs (`proxy_buffering off`, long
read timeout, HTTP/1.1).

Before using it, replace `example.com` (server_name and certificate paths) and
decide how the endpoint is protected:

- keep the bearer key unguessable and rotated,
- restrict by IP allowlist or Cloudflare if possible,
- never expose 8642 directly; only the TLS listener.

```bash
sudo cp nginx-hermes-api.conf /etc/nginx/sites-available/hermes-api
sudo ln -s /etc/nginx/sites-available/hermes-api /etc/nginx/sites-enabled/
sudo certbot --nginx -d example.com
sudo nginx -t && sudo systemctl reload nginx
```

Then point the app profile at `https://example.com/hermes-api`. The default
file-server URL is derived by swapping `:8642` → `:8643`, which does not work
behind a path/TLS proxy — set the profile's **Dosya sunucusu adresi** field to
the externally reachable file server URL (for example
`https://example.com/hermes-files`) and add a matching `location` block in
nginx (see the note at the end of the config file).
