#!/usr/bin/env bash
# Interactive walkthrough for renewing the secrets used by the Terraform
# workflows (plan.yml, apply.yml, destroy.yml). Every step says where to click
# and what to do, then waits for you. New credentials are tested against the
# provider before they are saved, and a Terraform plan on main verifies the set.
#
#   scripts/renew-secrets.sh             # menu
#   scripts/renew-secrets.sh status      # show the secrets and when they were last set
#   scripts/renew-secrets.sh all         # renew everything, verify once at the end
#   scripts/renew-secrets.sh tf          # TF_API_TOKEN            (Terraform Cloud)
#   scripts/renew-secrets.sh oci         # TF_PRIVATE_KEY, TF_FINGERPRINT, TF_USER_OCID, TF_TENANCY_OCID
#   scripts/renew-secrets.sh cloudflare  # TF_CLOUDFLARE_API_TOKEN, TF_CLOUDFLARE_ZONE_ID
#   scripts/renew-secrets.sh github      # GH_TOKEN                (GitHub fine-grained PAT)
#   scripts/renew-secrets.sh verify      # only run the verification plan
#
# Secrets are stored as GitHub Actions secrets and, if you agree, also as
# Dependabot secrets: workflows started by Dependabot only see Dependabot
# secrets, so without the copies the plan fails on every Dependabot PR.
#
# Secret values are read without echo and passed to gh on stdin; they are
# never printed, written to disk or put on a command line.

set -euo pipefail

TFC_ORG="mygermanium"
TFC_WORKSPACE="oracle-k8s"
TFC_TOKEN_NAME="gh-oracle-k8s"
OCI_REGION="eu-frankfurt-1"
CF_TOKEN_NAME="oracle-k8s-terraform"
GH_PAT_NAME="oracle-k8s GH Action"
PLAN_WORKFLOW="plan.yml"

# Secrets the workflows read, in display order.
ALL_SECRETS=(TF_API_TOKEN TF_USER_OCID TF_TENANCY_OCID TF_PRIVATE_KEY TF_FINGERPRINT
  TF_CLOUDFLARE_API_TOKEN TF_CLOUDFLARE_ZONE_ID GH_TOKEN)

# ---------- output helpers ----------
if [[ -t 1 ]]; then
  B=$'\e[1m'; DIM=$'\e[2m'; C=$'\e[36m'; G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; N=$'\e[0m'
else
  B=""; DIM=""; C=""; G=""; Y=""; R=""; N=""
fi

STEP=0
TOTAL=0
ALL_MODE=0
DEPENDABOT=""      # 1 = also store Dependabot copies, 0 = Actions only
CLEANUPS=()        # cleanup functions to run after verification (all mode)

title() { printf '\n%s══ %s ══%s\n' "$B$C" "$1" "$N"; }
step() { STEP=$((STEP + 1)); printf '\n%s[Step %d/%d] %s%s\n' "$B" "$STEP" "$TOTAL" "$1" "$N"; }
help() { printf '%s  ℹ %s%s\n' "$DIM" "$1" "$N"; }
do_() { printf '  %s→%s %s\n' "$C" "$N" "$1"; }
ok() { printf '  %s✔ %s%s\n' "$G" "$1" "$N"; }
warn() { printf '  %s⚠ %s%s\n' "$Y" "$1" "$N"; }
fail() { printf '  %s✖ %s%s\n' "$R" "$1" "$N"; }
die() { fail "$1"; exit 1; }

pause() { read -rp "  ${DIM}Press Enter when done (Ctrl+C to abort)…${N} " _; }

confirm() { # confirm "question" [default y|n]
  local ans def="${2:-y}" hint="[Y/n]"
  [[ $def == n ]] && hint="[y/N]"
  read -rp "  $1 $hint " ans
  ans="${ans:-$def}"
  [[ $ans =~ ^[Yy] ]]
}

read_secret() { # read_secret VAR "prompt"  (no echo)
  local _v
  while true; do
    read -rsp "  $2: " _v; echo
    [[ -n $_v ]] && break
    warn "Empty value, paste it again."
  done
  printf -v "$1" '%s' "$_v"
}

read_plain() { # read_plain VAR "prompt" "regex" "hint"  (echoed: identifiers, not secrets)
  local _v
  while true; do
    read -rp "  $2: " _v
    _v="${_v//[[:space:]]/}"
    [[ $_v =~ $3 ]] && break
    warn "$4"
  done
  printf -v "$1" '%s' "$_v"
}

open_url() {
  do_ "Open: ${B}$1${N}"
  if command -v wslview >/dev/null; then wslview "$1" >/dev/null 2>&1 || true
  elif command -v xdg-open >/dev/null; then xdg-open "$1" >/dev/null 2>&1 || true
  elif command -v open >/dev/null; then open "$1" >/dev/null 2>&1 || true
  fi
}

# ---------- GitHub secret helpers ----------
ask_dependabot() {
  [[ -n $DEPENDABOT ]] && return
  title "Where to store the secrets"
  help "Workflows started by Dependabot can't read Actions secrets, only Dependabot"
  help "secrets. Without copies there, the Terraform plan fails on every Dependabot PR"
  help "(e.g. 'Required token could not be found')."
  help "Trade-off: a Dependabot PR runs the bumped third-party actions with these"
  help "credentials. That is the same code that runs with them once the PR is merged."
  if confirm "Store each secret as an Actions secret ${B}and${N} a Dependabot secret?"; then
    DEPENDABOT=1; ok "Secrets go to Actions + Dependabot."
  else
    DEPENDABOT=0; warn "Secrets go to Actions only; plans on Dependabot PRs will keep failing."
  fi
}

set_secret() { # set_secret NAME  (value on stdin)
  local name="$1" value
  value="$(cat)"
  printf '%s' "$value" | gh secret set "$name" --repo "$REPO" >/dev/null
  if [[ $DEPENDABOT == 1 ]]; then
    printf '%s' "$value" | gh secret set "$name" --app dependabot --repo "$REPO" >/dev/null
    ok "$name saved (Actions + Dependabot)."
  else
    ok "$name saved (Actions)."
  fi
  unset value
}

secret_dates() { # secret_dates app  → "NAME DATE" lines
  gh api "repos/$REPO/$1/secrets" --jq '.secrets[] | "\(.name) \(.updated_at[:10])"' 2>/dev/null || true
}

# ---------- preflight ----------
preflight() {
  local c
  for c in gh curl openssl; do
    command -v "$c" >/dev/null || die "$c is not installed."
  done
  gh auth status >/dev/null 2>&1 || die "gh is not logged in. Run: gh auth login"
  REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) \
    || die "Run this from inside the oracle-k8s repo."
  [[ $REPO == */oracle-k8s ]] || warn "Expected the oracle-k8s repo, got $REPO."
  ok "GitHub repo: $REPO"
}

# ---------- status ----------
show_status() {
  title "Current secrets in $REPO"
  local actions dependabot name a d
  actions="$(secret_dates actions)"
  dependabot="$(secret_dates dependabot)"
  printf '\n  %-26s %-14s %-14s\n' "Secret" "Actions" "Dependabot"
  for name in "${ALL_SECRETS[@]}"; do
    a=$(awk -v n="$name" '$1==n{print $2}' <<<"$actions")
    d=$(awk -v n="$name" '$1==n{print $2}' <<<"$dependabot")
    printf '  %-26s %-14s %-14s\n' "$name" "${a:-${R}missing${N}}" "${d:-${DIM}—${N}}"
  done
  printf '\n'
  help "Dates are when each secret was last set, not when the credential expires."
  help "TF_COMPARTMENT_OCID is referenced by the workflows but not used by the Terraform"
  help "code (terraform/compartment.tf is commented out), so it is not needed."
}

# ---------- verification via a Terraform plan ----------
verify_with_plan() {
  step "Verify with a Terraform plan on main"
  help "Runs the '$PLAN_WORKFLOW' workflow manually on main: terraform init (TF_API_TOKEN)"
  help "and terraform plan (OCI key + Cloudflare token). It never applies anything."
  help "This checks the Actions secrets; the Dependabot copies hold the same values."
  if ! confirm "Start the plan now?"; then
    warn "Skipped. Run later: gh workflow run $PLAN_WORKFLOW --ref main"
    return
  fi
  local before id="" i
  before=$(gh run list --workflow "$PLAN_WORKFLOW" --event workflow_dispatch --limit 1 \
    --json databaseId --jq '.[0].databaseId // ""' 2>/dev/null || true)
  gh workflow run "$PLAN_WORKFLOW" --ref main >/dev/null
  do_ "Started, waiting for the run to appear…"
  for i in {1..20}; do
    sleep 3
    id=$(gh run list --workflow "$PLAN_WORKFLOW" --event workflow_dispatch --limit 1 \
      --json databaseId --jq '.[0].databaseId // ""' 2>/dev/null || true)
    [[ -n $id && $id != "$before" ]] && break
    id=""
  done
  [[ -n $id ]] || { warn "Could not find the run; check the Actions tab."; return; }
  do_ "Run: https://github.com/$REPO/actions/runs/$id"
  if gh run watch "$id" --exit-status >/dev/null 2>&1; then
    ok "Plan passed: Terraform Cloud, OCI and Cloudflare credentials all work."
    return
  fi
  fail "Plan failed. Likely cause from the log:"
  local log
  log=$(gh run view "$id" --log-failed 2>/dev/null || true)
  if grep -qiE 'Required token could not be found|401 Unauthorized|app.terraform.io.*(unauthorized|401)' <<<"$log"; then
    help "Terraform Cloud rejected TF_API_TOKEN → run: scripts/renew-secrets.sh tf"
  elif grep -qiE 'NotAuthenticated|401-NotAuthenticated|did not find a proper configuration for private key|fingerprint' <<<"$log"; then
    help "OCI rejected the API key → run: scripts/renew-secrets.sh oci"
  elif grep -qiE 'cloudflare|Invalid API Token|Authentication error' <<<"$log"; then
    help "Cloudflare rejected the token → run: scripts/renew-secrets.sh cloudflare"
  else
    help "No known credential error found; open the run link and read the failed step."
  fi
}

# ---------- TF_API_TOKEN ----------
renew_tf() {
  title "Renew TF_API_TOKEN (Terraform Cloud user token)"
  help "The workflows use this token to log in to Terraform Cloud, which holds the"
  help "Terraform state of workspace $TFC_ORG/$TFC_WORKSPACE (backend \"remote\")."
  STEP=0; TOTAL=4; ((ALL_MODE)) || TOTAL=6

  step "Create a new token in Terraform Cloud"
  help "Create a user token (an organization token can't run plans)."
  open_url "https://app.terraform.io/app/settings/tokens"
  do_ "Click ${B}Create an API token${N}"
  do_ "Description: ${B}$TFC_TOKEN_NAME${N}"
  do_ "Expiration: ${B}Custom${N}, about 1 year from today; write the date down"
  do_ "Click ${B}Generate token${N} and copy it (it is shown only once)"
  pause

  step "Paste the new token"
  help "Input is hidden. The token is checked against Terraform Cloud before saving."
  local token code
  while true; do
    read_secret token "Terraform Cloud token"
    if ! curl -fsS -o /dev/null -H "Authorization: Bearer $token" \
      https://app.terraform.io/api/v2/account/details; then
      fail "Terraform Cloud rejected this token. Copy it again (whole value)."
      continue
    fi
    code=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $token" \
      "https://app.terraform.io/api/v2/organizations/$TFC_ORG/workspaces/$TFC_WORKSPACE")
    if [[ $code == 200 ]]; then
      ok "Token is valid and can see workspace $TFC_ORG/$TFC_WORKSPACE."
      break
    fi
    fail "Token is valid but can't see workspace $TFC_ORG/$TFC_WORKSPACE (HTTP $code)."
    help "Create the token while logged in as a member of the $TFC_ORG organization."
  done

  step "Save it in GitHub"
  printf '%s' "$token" | set_secret TF_API_TOKEN
  unset token

  if ((ALL_MODE)); then
    CLEANUPS+=(cleanup_tf)
  else
    verify_with_plan
    cleanup_tf
  fi
}

cleanup_tf() {
  step "Terraform Cloud: delete the old token and record the expiry"
  help "Only delete the old token once the verification plan passed."
  open_url "https://app.terraform.io/app/settings/tokens"
  do_ "Delete the ${B}old${N} token used by this repo (the one with the earlier expiry)"
  do_ "Write the new expiry date in the ${B}README.md${N} secrets table (branch + PR)"
  do_ "Add a calendar reminder ~2 weeks before the new expiry"
  pause
  ok "TF_API_TOKEN renewed."
}

# ---------- OCI API key ----------
oci_fingerprint() { # oci_fingerprint keyfile → aa:bb:… (MD5 of the DER public key, as OCI shows it)
  openssl pkey -in "$1" -pubout -outform DER 2>/dev/null | openssl md5 -c | awk '{print $NF}'
}

oci_check() { # oci_check keyfile fingerprint tenancy user → HTTP status of a signed GET of the user
  local key="$1" fp="$2" tenancy="$3" user="$4"
  local host="identity.$OCI_REGION.oci.oraclecloud.com" rpath="/20160918/users/$4" now sig
  now=$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S GMT')
  sig=$(printf '(request-target): get %s\ndate: %s\nhost: %s' "$rpath" "$now" "$host" \
    | openssl dgst -sha256 -sign "$key" | openssl base64 -A)
  curl -s -o /dev/null -w '%{http_code}' \
    -H "date: $now" \
    -H "Authorization: Signature version=\"1\",keyId=\"$tenancy/$user/$fp\",algorithm=\"rsa-sha256\",headers=\"(request-target) date host\",signature=\"$sig\"" \
    "https://$host$rpath"
}

find_downloaded_key() { # newest *.pem in a Downloads folder, changed in the last 2 hours
  local d
  for d in "$HOME/Downloads" /mnt/c/Users/*/Downloads; do
    [[ -d $d ]] || continue
    find "$d" -maxdepth 1 -type f -name '*.pem' -mmin -120 -printf '%T@ %p\n' 2>/dev/null
  done | sort -rn | head -1 | cut -d' ' -f2-
}

renew_oci() {
  title "Renew the OCI API key (TF_PRIVATE_KEY, TF_FINGERPRINT, TF_USER_OCID, TF_TENANCY_OCID)"
  help "Terraform signs its Oracle Cloud API calls with an API key pair of your OCI user."
  help "You create a new key pair in the console; GitHub gets the private key, its"
  help "fingerprint and the user and tenancy OCIDs. The OCIDs are identifiers, not secrets,"
  help "but the workflows read them from secrets too."
  STEP=0; TOTAL=7; ((ALL_MODE)) || TOTAL=9

  step "Create a new API key in the OCI console"
  help "An OCI user can have at most 3 API keys. If you already have 3, delete one that"
  help "is not in use first (not the one Terraform uses today: that one goes last)."
  open_url "https://cloud.oracle.com/?region=$OCI_REGION"
  do_ "Sign in, click your ${B}profile icon${N} (top right) → ${B}My profile${N}"
  do_ "Open the ${B}Tokens and keys${N} tab (older consoles: ${B}API keys${N} under Resources)"
  do_ "Click ${B}Add API key${N} → ${B}Generate API key pair${N}"
  do_ "Click ${B}Download private key${N} (saves a .pem file to Downloads), then ${B}Add${N}"
  do_ "Leave the ${B}Configuration file preview${N} open: it shows user, fingerprint and tenancy"
  pause

  step "Point to the downloaded private key"
  local key found
  found="$(find_downloaded_key)"
  if [[ -n $found ]] && confirm "Use ${B}$found${N}?"; then
    key="$found"
  else
    while true; do
      read -rp "  Path to the .pem file: " key
      key="${key/#\~/$HOME}"
      [[ -f $key ]] && break
      warn "File not found: $key"
    done
  fi
  openssl pkey -in "$key" -noout 2>/dev/null || die "$key is not a readable private key."
  ok "Private key OK."

  step "Compare the fingerprint"
  local fp
  fp="$(oci_fingerprint "$key")"
  do_ "Fingerprint of this key: ${B}$fp${N}"
  help "It must match the 'fingerprint=' line in the Configuration file preview."
  confirm "Does it match?" || die "Wrong key file. Download the key of the new API key and start again."

  step "Copy the OCIDs from the Configuration file preview"
  local user tenancy
  read_plain user "user= (ocid1.user…)" '^ocid1\.user\.' "That's not a user OCID (starts with ocid1.user.)."
  read_plain tenancy "tenancy= (ocid1.tenancy…)" '^ocid1\.tenancy\.' "That's not a tenancy OCID (starts with ocid1.tenancy.)."

  step "Test the key against the OCI API"
  help "Sends one signed read-only request (get your own user) to $OCI_REGION."
  local code
  code="$(oci_check "$key" "$fp" "$tenancy" "$user")"
  case "$code" in
    200) ok "OCI accepted the key." ;;
    401) fail "OCI returned 401 NotAuthenticated."
         help "Check the OCIDs. A key added seconds ago can take a minute to become active."
         confirm "Wait 60 s and try again?" || die "Stopped; nothing was saved."
         sleep 60
         code="$(oci_check "$key" "$fp" "$tenancy" "$user")"
         [[ $code == 200 ]] || die "Still HTTP $code; nothing was saved."
         ok "OCI accepted the key." ;;
    *)   warn "Unexpected HTTP $code from OCI (network?)."
         confirm "Save the values anyway?" n || die "Stopped; nothing was saved." ;;
  esac

  step "Save them in GitHub"
  set_secret TF_PRIVATE_KEY <"$key"
  printf '%s' "$fp" | set_secret TF_FINGERPRINT
  printf '%s' "$user" | set_secret TF_USER_OCID
  printf '%s' "$tenancy" | set_secret TF_TENANCY_OCID

  step "Remove the downloaded private key"
  help "GitHub now holds the key. A copy in Downloads is a credential lying around;"
  help "if you ever need a new one, just run this script again."
  if confirm "Delete ${B}$key${N}?"; then
    if command -v shred >/dev/null; then shred -u "$key"; else rm -f "$key"; fi
    ok "Deleted."
  else
    warn "Kept. Move it somewhere safe (password manager), not in a synced folder."
  fi

  OCI_NEW_FP="$fp"
  if ((ALL_MODE)); then
    CLEANUPS+=(cleanup_oci)
  else
    verify_with_plan
    cleanup_oci
  fi
}

cleanup_oci() {
  step "OCI: delete the old API key"
  help "Only once the verification plan passed."
  open_url "https://cloud.oracle.com/?region=$OCI_REGION"
  do_ "${B}Profile icon${N} → ${B}My profile${N} → ${B}Tokens and keys${N}"
  do_ "In the API keys list (or ${B}API keys${N}), keep the key with fingerprint ${B}${OCI_NEW_FP:-<new>}${N}"
  do_ "On the old key: ${B}⋮ → Delete${N}"
  pause
  ok "OCI API key renewed."
}

# ---------- Cloudflare ----------
renew_cloudflare() {
  title "Renew TF_CLOUDFLARE_API_TOKEN (and TF_CLOUDFLARE_ZONE_ID)"
  help "Terraform creates the DNS A records of the VMs in Cloudflare with this token."
  help "It needs DNS edit permission on one zone. The zone ID is not a secret."
  STEP=0; TOTAL=4; ((ALL_MODE)) || TOTAL=6

  step "Find the zone ID"
  open_url "https://dash.cloudflare.com/"
  do_ "Click the domain the VM records live in"
  do_ "On its ${B}Overview${N} page, right column under ${B}API${N}: copy the ${B}Zone ID${N}"
  local zone
  read_plain zone "Zone ID" '^[0-9a-f]{32}$' "A zone ID is 32 hex characters."

  step "Create a new API token"
  open_url "https://dash.cloudflare.com/profile/api-tokens"
  do_ "Click ${B}Create Token${N} → template ${B}Edit zone DNS${N} → ${B}Use template${N}"
  do_ "Token name (pencil icon at the top): ${B}$CF_TOKEN_NAME${N}"
  do_ "Permissions: keep ${B}Zone · DNS · Edit${N}; click ${B}+ Add more${N}: ${B}Zone · Zone · Read${N}"
  do_ "Zone Resources: ${B}Include · Specific zone ·${N} the domain from the previous step"
  do_ "TTL: set an ${B}End Date${N} about 1 year from today; write it down"
  do_ "${B}Continue to summary${N} → ${B}Create Token${N} → copy it (shown only once)"
  pause

  step "Paste the new token"
  help "Input is hidden. The token is tested on the zone before saving."
  local token resp name
  while true; do
    read_secret token "Cloudflare API token"
    resp=$(curl -s -H "Authorization: Bearer $token" \
      "https://api.cloudflare.com/client/v4/zones/$zone/dns_records?per_page=1" || true)
    if [[ $resp == *'"success":true'* ]]; then
      name=$(curl -s -H "Authorization: Bearer $token" "https://api.cloudflare.com/client/v4/zones/$zone" \
        | sed -n 's/.*"name":"\([^"]*\)".*/\1/p' | head -1)
      ok "Token can read the DNS records of zone ${name:-$zone}."
      break
    fi
    fail "Cloudflare rejected the token for this zone."
    help "Wrong token, or the token's Zone Resources don't include this zone."
  done

  step "Save them in GitHub"
  printf '%s' "$token" | set_secret TF_CLOUDFLARE_API_TOKEN
  printf '%s' "$zone" | set_secret TF_CLOUDFLARE_ZONE_ID
  unset token

  if ((ALL_MODE)); then
    CLEANUPS+=(cleanup_cloudflare)
  else
    verify_with_plan
    cleanup_cloudflare
  fi
}

cleanup_cloudflare() {
  step "Cloudflare: delete the old token"
  help "Only once the verification plan passed."
  open_url "https://dash.cloudflare.com/profile/api-tokens"
  do_ "Find the old token used by this repo → ${B}⋯ → Delete${N} (keep $CF_TOKEN_NAME)"
  pause
  ok "Cloudflare token renewed."
}

# ---------- GH_TOKEN ----------
renew_github() {
  title "Renew GH_TOKEN (GitHub fine-grained personal access token)"
  help "The plan and apply jobs use it to post the plan/apply output as PR comments, and"
  help "apply uses it to download the saved plan artifact of the PR."
  STEP=0; TOTAL=4; ((ALL_MODE)) || TOTAL=5

  step "Create a new fine-grained token on GitHub"
  open_url "https://github.com/settings/personal-access-tokens/new"
  do_ "Token name: ${B}$GH_PAT_NAME $(date +%Y)${N}"
  do_ "Expiration: ${B}Custom${N}, about 1 year from today; write the date down"
  do_ "Resource owner: ${B}${REPO%%/*}${N}"
  do_ "Repository access: ${B}Only select repositories${N} → ${B}${REPO#*/}${N}"
  do_ "Permissions → Repository permissions:"
  do_ "   ${B}Actions: Read-only${N}            (download the plan artifact)"
  do_ "   ${B}Pull requests: Read and write${N} (plan/apply comments)"
  do_ "   (Metadata: Read-only is added automatically)"
  do_ "Click ${B}Generate token${N} and copy it"
  pause

  step "Paste the new token"
  help "Input is hidden. The token is tested on this repo before saving."
  local token code exp
  while true; do
    read_secret token "GitHub token"
    code=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $token" \
      "https://api.github.com/repos/$REPO")
    if [[ $code != 200 ]]; then
      fail "GitHub returned HTTP $code for $REPO: wrong token or the repo isn't selected."
      continue
    fi
    code=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $token" \
      "https://api.github.com/repos/$REPO/actions/artifacts?per_page=1")
    if [[ $code != 200 ]]; then
      fail "The token can't read Actions artifacts (HTTP $code): set Actions to Read-only."
      continue
    fi
    exp=$(curl -s -D - -o /dev/null -H "Authorization: Bearer $token" "https://api.github.com/repos/$REPO" \
      | tr -d '\r' | awk -F': ' 'tolower($1)=="github-authentication-token-expiration"{print $2}')
    ok "Token works on $REPO${exp:+, expires $exp}."
    help "Write access to pull requests is proven by the next plan comment on a PR."
    break
  done

  step "Save it in GitHub"
  printf '%s' "$token" | set_secret GH_TOKEN
  unset token

  if ((ALL_MODE)); then
    CLEANUPS+=(cleanup_github)
  else
    cleanup_github
  fi
}

cleanup_github() {
  step "GitHub: delete the old token and record the expiry"
  open_url "https://github.com/settings/personal-access-tokens"
  do_ "Delete the ${B}old${N} oracle-k8s token (keep the one created today)"
  do_ "Write the new expiry date in the ${B}README.md${N} secrets table (branch + PR)"
  pause
  ok "GH_TOKEN renewed."
}

# ---------- all ----------
renew_all() {
  ALL_MODE=1
  title "Renew all secrets"
  help "Order: Terraform Cloud → OCI → Cloudflare → GitHub. Then one plan verifies the"
  help "set, and only after that you delete the old credentials."
  confirm "Start?" || exit 0
  renew_tf
  renew_oci
  renew_cloudflare
  renew_github
  title "Verify and clean up"
  STEP=0; TOTAL=$((1 + ${#CLEANUPS[@]}))
  verify_with_plan
  local f
  for f in "${CLEANUPS[@]}"; do "$f"; done
  show_status
  ok "All secrets renewed."
}

# ---------- main ----------
main() {
  title "Secret renewal for the oracle-k8s Terraform workflows"
  preflight

  local choice="${1:-}"
  if [[ -z $choice ]]; then
    printf '\n  What do you want to do?\n'
    printf '    s) Show the secrets and when they were last set\n'
    printf '    a) Renew everything (guided, ~20 minutes)\n'
    printf '    1) TF_API_TOKEN              Terraform Cloud user token\n'
    printf '    2) OCI API key               TF_PRIVATE_KEY, TF_FINGERPRINT, TF_USER_OCID, TF_TENANCY_OCID\n'
    printf '    3) Cloudflare                TF_CLOUDFLARE_API_TOKEN, TF_CLOUDFLARE_ZONE_ID\n'
    printf '    4) GH_TOKEN                  GitHub fine-grained token for PR comments\n'
    printf '    v) Only run the verification plan\n'
    printf '    q) Quit\n'
    read -rp "  Choice: " choice
  fi

  case "$choice" in
    s|status) show_status; return ;;
    v|verify) STEP=0; TOTAL=1; verify_with_plan; return ;;
    q|Q) exit 0 ;;
  esac

  ask_dependabot
  case "$choice" in
    a|all) renew_all ;;
    1|tf|TF_API_TOKEN) renew_tf ;;
    2|oci) renew_oci ;;
    3|cf|cloudflare) renew_cloudflare ;;
    4|gh|github|GH_TOKEN) renew_github ;;
    *) die "Unknown choice: $choice" ;;
  esac
}

main "$@"
