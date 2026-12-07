# Host reverse proxy

[nginx.host.example.conf](nginx.host.example.conf) shows the two virtual hosts from the deployment, with example domains. Nginx terminates TLS and forwards requests by hostname: n8n to loopback port 5678, WAHA to loopback port 3000. Both preserve WebSocket upgrades; WAHA uses 300-second upstream read and send timeouts. HTTP redirects to HTTPS.

This is a reference for host Nginx, not a replacement for [the local Compose proxy](nginx.demo.conf). The local demo does not publish WAHA or n8n directly. For a host deployment, bind the upstream ports to loopback, substitute the domain and certificate paths, and validate the resulting file with `nginx -t` before reloading. No certificate or private key is included. The deployment's Certbot and access-control includes are not reproduced.

The proxy does not authenticate requests. Before exposing WAHA, configure its API key and restrict access to the API and administrative routes as appropriate. For n8n, set its public HTTPS editor and webhook URLs, secure cookies, and the actual number of trusted proxy hops.

References: [Nginx WebSocket proxying](https://nginx.org/en/docs/http/websocket.html) and [Nginx HTTPS servers](https://nginx.org/en/docs/http/configuring_https_servers.html).
