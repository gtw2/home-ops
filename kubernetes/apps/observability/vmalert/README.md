# vmalert

Alerts on logs. vmalert asks VictoriaLogs the questions in `app/rules`, and
Prometheus reads the answers as the metric `vmalert_alerts_firing`. From there
`app/prometheusrule.yaml` makes the line on homepage's Security tile, and the
message to the phone.

A new alert needs its name in both files.

## Failed logins

| Source | Covers |
| --- | --- |
| authentik | every app that signs in through it: a wrong password, or an unknown username |
| The logs of Home Assistant and Wizarr | these two answer 200 to a wrong password |
| The gateways | every app with a login form of its own: a POST to a login path that is refused |

A new app needs nothing here if it answers a wrong password with 400, 401 or 403 on
one of the login paths in the rule. Try it once with a wrong password.

**Not seen:**

- Sonarr, Radarr, Prowlarr, pgAdmin, Scrob and SABnzbd. They answer with a redirect
  either way. They can only be reached from home.
- Plex, which signs in at plex.tv.
- Passwords sent with an API request instead of a login.

Five failures in 10 minutes set it off. In the 14 days before the rule there were
never more than two.

## Threats from inside

The UniFi gateway blocked something that a device in the house started: an intrusion
rule matched, or the target is on Spamhaus's list of criminal networks. Threats from
outside are only on the dashboard, because most are replies from big sites that look
like an attack.

The workstation's ssh connections to GitHub, the NAS and the VPS are left out. Many
in a row look like a scan, and that set it off 7 times in 30 days.

## Missing logs

Without logs, the rules are quiet for the wrong reason, so missing logs show on the
tile too. The gateway's log is special: it writes only when something happens, and has
been silent for 14 hours. The rule therefore watches unpoller, which fetches that log
every 2 minutes and reports each failure.
