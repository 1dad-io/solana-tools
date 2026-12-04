# Public RPC and snapshot proxy

Deploying this release with `rpc_proxy` unset or set to `0` uses the existing validator, UFW and WS paths. Install OpenResty only on a host that will run the proxy. This integration uses a dedicated native Ubuntu OpenResty service with Agave.

| Host configuration | Default | Use |
|---|---|---|
| `rpc_proxy` | `0` | Set to `1` for the proxy |
| `rpc_proxy_backend_port` | `18899` | Loopback Agave HTTP port. WS uses the next port |
| `rpc_proxy_snapshot_rate` | `64m` | NGINX limit per archive response, in bytes per second with optional k or m suffix |
| `rpc_proxy_snapshot_per_ip` | `2` | Concurrent snapshot requests per source |
| `rpc_proxy_snapshot_total` | `8` | Concurrent snapshot requests across workers and clients |

The public port comes from the validator unit (default 8899). Enable only with explicit `private_rpc=0`, an empty `setup_ufw_rpc=` and Agave selected. The host override takes precedence over the unit's `--private-rpc`. The supplied units already use `--no-port-check`. Agave's bootstrap TCP check probes the backend ports, which are loopback-only in this configuration.

Public HTTP clients can call getSlot, getHighestSnapshotSlot, getGenesisHash and getVersion on `POST /`. Public requests have a 16 KiB body limit, require Content-Length and are limited to ten per minute per IP with a burst allowance of two. Public batches are rejected. Loopback and the bound peer have Agave's enabled RPC methods, including batches, without the public rate limit. Trust uses the TCP source address. If binding for the first time before the peer trusts this host, supply the peer's known junk public key to the existing bind command. Apply the proxy configuration after a manual change to ssh_host, including removing it.

WS uses the existing RPC port plus one. A WS setting of 0 binds it to loopback, an empty setting allows public access, and a list allows the configured IPv4 addresses and networks. Bound RPC access alone grants no WS access. Some Agave builds publish the same gossip address for HTTP and pubsub with an explicit public RPC address. Clients requiring WS on those builds should use the explicit WS port. Check the advertised addresses on the deployed release.

## Stage on the unstaked testnet secondary

1. Confirm the primary is healthy and voting. Record the secondary's live identity, watchdog state, systemd unit, current UFW rules and `ss -lntp` output. Check ports 18899 and 18900 are free. Leave the live host configuration and the primary in place during staging.
2. Install the native OpenResty package from its Ubuntu 24.04 repository on the secondary. Verify `/usr/bin/openresty -V`. Use a dedicated service instance. For a new dedicated instance, run `sudo systemctl disable --now openresty` after package installation so the stock service stays off during staging. Keep any unrelated existing OpenResty service in operation on its own host. [Official package instructions](https://openresty.org/en/linux-packages.html)
3. From the checkout, make a permission-preserving copy of the host configuration as `solana-tools.conf.proxy`. In **that copy**, set `rpc_proxy=1`, `private_rpc=0` and `setup_ufw_rpc=`. Retain the host's WS policy. Review the unit's actual bind address, public IP, RPC port and port-check flag. The supported public IPv4 listener is 0.0.0.0.
4. Run the checks below. The HTTP fixture uses only loopback, temporarily binds ports 28899 and 28909, and should run as the ordinary user. The stage command stays in the foreground and forwards to the existing validator on localhost. Use a second terminal for the curl checks. Stop the stage with Ctrl-C and verify the staging ports have been released.

```bash
bash tests/test-rpc-proxy.sh
bash tests/test-rpc-proxy-http.sh
./solana.sh rpc-proxy check ./solana-tools.conf.proxy
./solana.sh rpc-proxy stage ./solana-tools.conf.proxy
```

```bash
curl -fsS http://127.0.0.1:18899/jag-snap/version
curl -fsS -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"getHealth"}' http://127.0.0.1:18899/
curl -fsSI http://127.0.0.1:18899/snapshot.tar.bz2
curl -fsSI http://127.0.0.1:18899/incremental-snapshot.tar.bz2
```

## Cut over and verify

Save a distinct copy of the original host configuration for rollback. While Agave still serves its old port, run `rpc-proxy apply` to validate the generated config, install it at `/etc/openresty/rpc-proxy.conf` and copy the systemd drop-in from the matching path under the checkout’s `etc/` tree. Keep OpenResty disabled at boot during this step.

```bash
./solana.sh rpc-proxy apply ./solana-tools.conf.proxy
```

1. Confirm the secondary is still unstaked. Pause its watchdog using the existing procedure and record whether it was already disabled. Stop only the secondary validator using its normal service workflow. Confirm the public and backend listener pairs are free.
2. Start OpenResty and check both `systemctl is-active openresty` and its local version endpoint. A failed bind or startup here is grounds to roll back. Activate the reviewed candidate with `mv ./solana-tools.conf.proxy ./solana-tools.conf`. Once that succeeds, run `sudo systemctl enable openresty`, then start the secondary validator. The two services can subsequently restart independently.
3. Verify with `ss -lntp` that Agave HTTP and WS bind only to 127.0.0.1 and OpenResty owns the public listener. Check the local getHealth result, the live unstaked identity and the primary's ongoing votes. Confirm the host's WAN address and public port from an independent gossip observer.
4. Apply the intended public RPC firewall rule **after** confirming OpenResty owns the port. For default ports the existing setup's rule is `sudo ufw allow 8899/tcp comment 'solana_rpc'`. Preserve all bound-peer and WS rules. From an untrusted external address check an allowed method, rejection of getHealth and a mixed batch, and failure to reach 18899 and 18900. From the bound peer verify getIdentity. Check an actual WS subscription from an allowed source and rejection from a denied one.
5. Fetch both snapshot aliases and follow their redirects from outside the host. Test HEAD and Range against the actual Agave build. A backend that ignores Range can return a full 200 response. Confirm the final URL points to the public endpoint. Check bytes, elapsed time and overlapping downloads in `/var/log/openresty/solana-snapshots.log`. At the Cherry defaults, eight sustained transfers give approximately 4.29 Gbit/s of snapshot payload. Measure total interface egress separately.
6. Confirm the proxy and validator recover after separate service restarts and an attended secondary reboot. Keep the secondary watchdog paused.
7. From the **voting primary**, run the watchdog’s read-only health check against the secondary over the normal peer route. Run the six calls back to back to check the trusted-peer rate exemption.

   ```bash
   (
     set -euo pipefail
     cd ~/solana-tools
     peer=$(./solana.sh export ssh_host)
     port=$(./solana.sh export rpc_port)
     test -n "$peer"
     for i in {1..6}; do
       curl -fsS --max-time 5 "http://${peer}:${port}/" \
         -H 'Content-Type: application/json' \
         -d '{"jsonrpc":"2.0","id":1,"method":"getHealth"}' |
         jq -e '.result == "ok"'
     done
   )
   ```

   Expect six `true` results. On failure, keep the secondary watchdog paused. For HTTP 403 or 429, check that the source IP seen by OpenResty matches the secondary’s configured `ssh_host`. For an Agave health error, wait for the secondary to catch up and repeat the check.
8. Once the check passes, confirm the primary is still voting and the secondary still has its junk identity. Restore the secondary watchdog only if it was enabled before cutover.

Subsequent proxy policy changes use `./solana.sh rpc-proxy apply`. It tests a candidate before installing it, reloads an active service, and checks the generation served over loopback. Changes to port assignments require another coordinated cutover.

## Roll back

On the unstaked secondary, pause the watchdog as above. Restore the previous RPC firewall restrictions **before** exposing direct Agave RPC. Remove only wildcard rules added for this rollout. Stop the secondary validator, then stop and disable the dedicated OpenResty service. Confirm the public ports are free. Restore the original host config, start the validator and verify its identity, RPC, WS, gossip advertisement and watchdog state. The saved config also restores the original private RPC setting. Remove the solana-rpc systemd drop-in and run daemon-reload if retiring the proxy.
