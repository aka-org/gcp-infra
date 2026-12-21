# The site's domain at Cloudflare, in front of production: the DNS records,
# the zone's TLS and HTTPS settings, and its rules. Cloudflare's proxy
# answers for every name; behind it:
#   - vgcrival.com    -> the site's load balancer (the global address
#                        `pokechamps-web`, ../shared), over HTTPS checked
#                        against Cloudflare's Origin certificate, which the
#                        app's Ingress serves (the certificate itself is
#                        made and stored by hand: docs/manual-setup.md);
#   - www.            -> redirected to the bare domain;
#   - cdn.            -> the public bucket named after it (`cdn.<domain>`,
#                        ../shared), through Cloud Storage's
#                        c.storage.googleapis.com endpoint, which serves a
#                        bucket by the request's Host.
# Cloudflare caches what the origin's Cache-Control allows (the jobs set
# it per file: a year for sprites and icons, no-cache for data) and never
# caches pages, so nothing here decides freshness. The one page it caches
# is robots.txt (Cloudflare's default for that file): the app's route sends
# an hour's max-age and stale-if-error, so the edge answers from its copy
# while the web pods are down. Always Online is kept off below, since it
# would cancel stale-if-error.
#
# Nothing secret is in this stage or its state. Cloudflare is reached with
# an API token from the environment (CLOUDFLARE_API_TOKEN): in CI a
# read-only one for plans and an editing one for applies, both GitHub
# secrets (docs/manual-setup.md, "Cloudflare").
#
# Applied by CI after ../shared, which reserves the address and makes the
# bucket.

terraform {
  required_version = ">= 1.11.4"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.11, < 9"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.0"
    }
  }
}

provider "google" {
  project = var.project_id
}

# The token comes from CLOUDFLARE_API_TOKEN.
provider "cloudflare" {}

data "cloudflare_zone" "site" {
  filter = {
    name = var.domain
  }
}

# The load balancer's address: reserved in ../shared, named in the app's
# Ingress.
data "google_compute_global_address" "web" {
  name = "pokechamps-web"
}

locals {
  zone_id = data.cloudflare_zone.site.zone_id
}

# --- records -------------------------------------------------------------

resource "cloudflare_dns_record" "apex" {
  zone_id = local.zone_id
  name    = var.domain
  type    = "A"
  content = data.google_compute_global_address.web.address
  proxied = true
  ttl     = 1 # automatic: a proxied record's own TTL is Cloudflare's
  comment = "The site: production's load balancer (gcp-infra pokechamps/prod/edge)"
}

# Only there for the proxy to answer the name: the redirect rule below
# sends every request on to the bare domain, so the address is never
# reached (100:: is the discard prefix, Cloudflare's own suggestion for a
# redirect-only name).
resource "cloudflare_dns_record" "www" {
  zone_id = local.zone_id
  name    = "www.${var.domain}"
  type    = "AAAA"
  content = "100::"
  proxied = true
  ttl     = 1
  comment = "Redirected to the bare domain (gcp-infra pokechamps/prod/edge)"
}

resource "cloudflare_dns_record" "cdn" {
  zone_id = local.zone_id
  name    = "cdn.${var.domain}"
  type    = "CNAME"
  content = "c.storage.googleapis.com"
  proxied = true
  ttl     = 1
  comment = "The data bucket cdn.${var.domain} (gcp-infra pokechamps/prod/edge)"
}

# Proves to Google that the domain is ours, which Cloud Storage requires
# before a bucket may be named after it. Google checks again from time to
# time, so the record stays.
resource "cloudflare_dns_record" "google_verification" {
  count   = var.google_site_verification == "" ? 0 : 1
  zone_id = local.zone_id
  name    = var.domain
  type    = "TXT"
  content = "\"${var.google_site_verification}\""
  ttl     = 3600
  comment = "Google Search Console: domain ownership (gcp-infra pokechamps/prod/edge)"
}

# Makes the domain the handle of the site's Bluesky account (@vgcrival.com):
# Bluesky reads `_atproto.<domain>` for the account's DID before it lets the
# account take the domain as its handle (docs/manual-setup.md, "Bluesky").
resource "cloudflare_dns_record" "bluesky_handle" {
  count   = var.bluesky_did == "" ? 0 : 1
  zone_id = local.zone_id
  name    = "_atproto.${var.domain}"
  type    = "TXT"
  content = "\"did=${var.bluesky_did}\""
  ttl     = 3600
  comment = "Bluesky: the domain as the account's handle (gcp-infra pokechamps/prod/edge)"
}

# --- TLS and HTTPS ------------------------------------------------------
#
# A zone setting always exists at Cloudflare: Terraform sets its value and
# can't delete it (the provider warns so on every apply). Taking one out of
# this file leaves Cloudflare's value as it was; to undo a setting, set it
# back here instead.

# Cloudflare to the origin over HTTPS with the certificate checked: Full
# (strict). The origin is the load balancer with Cloudflare's Origin
# certificate; cdn. has its own rule below.
resource "cloudflare_zone_setting" "ssl" {
  zone_id    = local.zone_id
  setting_id = "ssl"
  value      = "strict"
}

resource "cloudflare_zone_setting" "always_use_https" {
  zone_id    = local.zone_id
  setting_id = "always_use_https"
  value      = "on"
}

resource "cloudflare_zone_setting" "min_tls_version" {
  zone_id    = local.zone_id
  setting_id = "min_tls_version"
  value      = "1.2"
}

# HSTS: browsers that have seen the site use HTTPS only, for every host of
# the zone (cdn. included), and nosniff on everything Cloudflare serves. The
# app sends its other security headers itself (the pokechamps repo,
# web/server.js). A long max_age is hard to undo -- a browser keeps it until
# it runs out -- so it started at a day (86400 s) and moved to a year
# (31536000) once a week passed with nothing broken and the Content
# Security Policy was enforced; not preloaded.
resource "cloudflare_zone_setting" "security_header" {
  zone_id    = local.zone_id
  setting_id = "security_header"
  value = {
    strict_transport_security = {
      enabled            = true
      max_age            = 31536000
      include_subdomains = true
      nosniff            = true
      preload            = false
    }
  }
}

# --- caching ------------------------------------------------------------

# Off, so Cloudflare honours the origin's stale-if-error: while Always
# Online is on, Cloudflare ignores that directive (its "Origin Cache
# Control" docs). The pokechamps route for robots.txt sends it, so crawlers
# get the cached robots.txt instead of a 5xx when the web pods are down:
# Google stops crawling a site for 12 hours when robots.txt answers 5xx.
# What this gives up is Always Online's own fallback: the Internet
# Archive's copies of pages, shown to visitors during an outage.
resource "cloudflare_zone_setting" "always_online" {
  zone_id    = local.zone_id
  setting_id = "always_online"
  value      = "off"
}

# --- rules --------------------------------------------------------------

# www. to the bare domain, path and query kept.
resource "cloudflare_ruleset" "redirects" {
  zone_id = local.zone_id
  name    = "Redirects"
  kind    = "zone"
  phase   = "http_request_dynamic_redirect"

  rules = [{
    description = "www to the bare domain"
    expression  = "(http.host eq \"www.${var.domain}\")"
    action      = "redirect"
    action_parameters = {
      from_value = {
        status_code = 301
        target_url = {
          expression = "concat(\"https://${var.domain}\", http.request.uri.path)"
        }
        preserve_query_string = true
      }
    }
  }]
}

# cdn. reaches Cloud Storage, whose certificate names Google's hosts, not
# ours: Full, encrypted without checking the name, for that host only.
resource "cloudflare_ruleset" "config" {
  zone_id = local.zone_id
  name    = "Configuration"
  kind    = "zone"
  phase   = "http_config_settings"

  rules = [{
    description = "cdn: Cloud Storage's certificate names Google's hosts"
    expression  = "(http.host eq \"cdn.${var.domain}\")"
    action      = "set_config"
    action_parameters = {
      ssl = "full"
    }
  }]
}

# Meta's crawler kept requesting the pages computed per request -- /build
# and /matchup read a team from the address, so every team card's link is a
# new page costing the API seconds; /settings/ only sets a cookie and
# redirects there; /card/ answers hover cards' JSON -- although the site's
# robots.txt disallows them: 3,968 /build requests on 20 Nov between 19:00
# and 23:00 UTC, without once fetching robots.txt (ClaudeBot, re-reading it,
# stopped). Also on addresses naming a regulation or a season
# (`regulation=`, `season=M...`), which robots.txt disallows too: each past
# regulation's or season's pages cost an API pod 30-60 s to load, and the
# crawlers walking them all made old regulations six times the live one's
# API requests (20-21 Nov). Meta's second crawler, meta-webindexer, ignores
# robots.txt the same way: 4,053 /build and 260 /matchup requests on 16 Dec,
# and every How to play read on the API of 16-17 Dec (78 reads, a median
# 10.7 s each). Both are blocked on those pages only, so they can still read
# every page robots.txt allows.
resource "cloudflare_ruleset" "firewall" {
  zone_id = local.zone_id
  name    = "Firewall"
  kind    = "zone"
  phase   = "http_request_firewall_custom"

  rules = [{
    description = "Meta's crawlers on pages robots.txt disallows"
    expression = join(" ", [
      "(http.user_agent contains \"meta-externalagent\"",
      "or http.user_agent contains \"meta-webindexer\")",
      "and (starts_with(http.request.uri.path, \"/build\")",
      "or starts_with(http.request.uri.path, \"/matchup\")",
      "or starts_with(http.request.uri.path, \"/settings/\")",
      "or starts_with(http.request.uri.path, \"/card/\")",
      "or http.request.uri.query contains \"regulation=\"",
      "or http.request.uri.query contains \"season=M\")",
    ])
    action = "block"
    }, {
    # A scraper walked a Pokemon page's build filters (`?with=ability:...|
    # item:...`, any combination) from a pool of residential addresses:
    # about 4,500 page requests in 13 minutes on 26 Nov 2026, at most 2 from
    # any one address, which ran both web pods out of CPU until both failed
    # their health check (44 requests answered 502). A per-address rate
    # limit can't see that, so filtered pages ask for Cloudflare's managed
    # challenge (passed by a browser, mostly without a click). The site's
    # own filter taps fetch `/__data.json` (SvelteKit's client navigation)
    # and pass untouched, so a visitor filtering on the page never sees it;
    # one opening a shared filtered link may. Known bots (Cloudflare's
    # verified list) pass; robots.txt already asks them to skip these
    # addresses.
    description = "Filtered Pokemon pages: challenge non-browsers"
    expression = join(" ", [
      "(http.host eq \"${var.domain}\")",
      "and (http.request.uri.query contains \"with=\")",
      "and not ends_with(http.request.uri.path, \"/__data.json\")",
      "and not cf.client.bot",
    ])
    action = "managed_challenge"
    }, {
    # The same scraper's pattern moved to the tool pages, which read a team
    # from the address and cost the API seconds per new one: on 27 Nov 2026
    # 08:30-08:55 UTC, API requests rose from 175 to 6,724 per 10 minutes
    # (/build 3,643, /matchup 841, /calc 744), spread over many countries
    # and 30 rotating browser user agents (Brazil 2,365, US 1,442,
    # Bangladesh 812 requests), until both API pods failed their readiness
    # probe and then both web pods (about 1,600 answers 5xx). A page load of
    # /build, /tools/calc or /matchup with a query asks for the managed
    # challenge. The site's own moves between teams (links, the picker, the
    # import form's redirect) are client navigations fetching `/__data.json`
    # and pass untouched; the import form's POST passes (GET and HEAD only);
    # a shared team link opened in a new tab may show the challenge once,
    # then Cloudflare's clearance cookie lets that browser through. Known
    # bots pass, as on the rule above (robots.txt disallows these pages).
    description = "Tool pages with a query: challenge non-browsers"
    expression = join(" ", [
      "(http.host eq \"${var.domain}\")",
      "and (http.request.uri.path in {\"/build\" \"/tools/calc\" \"/matchup\"})",
      "and (http.request.uri.query ne \"\")",
      "and (http.request.method in {\"GET\" \"HEAD\"})",
      "and not cf.client.bot",
    ])
    action = "managed_challenge"
    }, {
    # A crawler under 73 rotating Chrome/Edge user agents, ignoring
    # robots.txt, loads `/settings/<choice>?...&next=<page>` links (each only
    # sets a preference cookie and redirects to `next`): 200-2,100 requests
    # an hour from 17 to 19 Dec 2026. On 18 Dec at 14:48 UTC it rose to
    # 266-438 page requests a minute, 940 of its 2,100 in four minutes on
    # `/settings/`, the rest mostly on past regulations' pages; with the API
    # rebuilding those regulations after a version run, the web pods shed
    # 238 requests (503) and 28 pages timed out (502) over 14:49-14:51 UTC.
    # So a `/settings/` request asks for the managed challenge. The site's
    # own clicks on those links send `x-preference: 1` from the page's
    # script (pokechamps web/src/lib/prefs.ts) and pass untouched; without
    # it (no JavaScript, or a refused fetch) the click loads the link, the
    # challenge shows once, and Cloudflare's clearance cookie then lets the
    # request through to its redirect, which lands on `next`, a page this
    # rule doesn't match. Pages with `?regulation=` stay open (the owner's
    # choice, 19 Dec). Known bots pass, as above (robots.txt disallows
    # `/settings/`).
    description = "Settings links: challenge non-browsers"
    expression = join(" ", [
      "(http.host eq \"${var.domain}\")",
      "and starts_with(http.request.uri.path, \"/settings/\")",
      "and not any(http.request.headers[\"x-preference\"][*] eq \"1\")",
      "and not cf.client.bot",
    ])
    action = "managed_challenge"
  }]
}

# The tool pages' challenge above doesn't stop a scraper whose browser has
# solved it once: Cloudflare's security events for 1 Dec 19:05-19:35 UTC
# show 4 challenges against 8,415 requests from one agent. So the free
# plan's one rate-limiting rule counts, per address, requests to the same
# three paths (known bots, which robots.txt already steers away, excepted;
# the free plan refuses the query string in a rate-limiting expression, so
# queryless loads count too, as in the measurement below) and blocks the address for the rest of 10 seconds once it makes
# more than 10 in 10. Read from Cloudflare's analytics, 4-5 Dec 2026, the
# three paths over 23 hours (one-minute resolution, queryless loads
# included): the
# addresses other than the three busiest made 1-2 requests in most of their
# minutes and 25 at most (189 address-minutes; some of them are the same
# scraper); the three busiest made 339, 65 and 25 in their busiest minute
# (57, 11 and 4 per 10 s on average). The one address busy all day is
# GPTBot (16,493 requests, at most 21 a minute): a verified bot, not
# counted. Cloudflare counts per data centre, so the characteristics name
# the colo as well as the address (the API refuses the address alone); an
# address reaches us through one colo at a time.
resource "cloudflare_ruleset" "rate_limit" {
  zone_id = local.zone_id
  name    = "Rate limit"
  kind    = "zone"
  phase   = "http_ratelimit"

  rules = [{
    description = "Tool pages: more than 10 in 10 seconds from one address"
    expression = join(" ", [
      "(http.host eq \"${var.domain}\")",
      "and (http.request.uri.path in {\"/build\" \"/tools/calc\" \"/matchup\"})",
      "and (http.request.method in {\"GET\" \"HEAD\"})",
      "and not cf.client.bot",
    ])
    action = "block"
    ratelimit = {
      characteristics     = ["cf.colo.id", "ip.src"]
      period              = 10
      requests_per_period = 10
      mitigation_timeout  = 10
    }
  }]
}
