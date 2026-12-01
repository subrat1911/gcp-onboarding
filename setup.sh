#!/usr/bin/env bash
#
# Mitigata GCP onboarding — grants Mitigata's per-tenant scanner service account
# read-only access to your Google Cloud projects. Run it in Cloud Shell.
#
# You create NO service account and NO key. This script only:
#   1. adds read-only IAM role bindings for the Mitigata service account you pass;
#   2. reports (read-only) which of the APIs the scanner reads are already enabled.
#
# It never enables, disables or changes APIs or resources. Checks that need an API
# you have not enabled are shown as "Not scanned" in Mitigata.
#
# Usage:
#   bash setup.sh --sa=org-<id>@<mitigata-project>.iam.gserviceaccount.com [scope]
#
# Scope (pick one; with none you get an interactive menu):
#   --project=proj-a,proj-b    specific projects
#   --folder=123456789         every project under a folder (recursively)
#   --organization=123456789   every project in the organization
#
# Options:
#   --yes                                   do not ask for confirmation
#
# Safe to re-run: adding an existing binding is a no-op.

set -uo pipefail

# --------------------------------------------------------------------------- config

# APIs the scanner reads. Only REPORTED (enabled or not) — never enabled by this script.
APIS=(
  compute.googleapis.com
  storage.googleapis.com
  sqladmin.googleapis.com
  bigquery.googleapis.com
  dataproc.googleapis.com
  container.googleapis.com
  cloudkms.googleapis.com
  iam.googleapis.com
  cloudresourcemanager.googleapis.com
  apikeys.googleapis.com
  cloudasset.googleapis.com
  logging.googleapis.com
  monitoring.googleapis.com
  securitycenter.googleapis.com
  dns.googleapis.com
  accesscontextmanager.googleapis.com
  containeranalysis.googleapis.com
  accessapproval.googleapis.com
  essentialcontacts.googleapis.com
  policyanalyzer.googleapis.com
  serviceusage.googleapis.com
  securitycentermanagement.googleapis.com
)

# Granted on each project, or once on the folder / organization (inherited).
RESOURCE_ROLES=(
  roles/viewer
  roles/iam.securityReviewer
  roles/cloudkms.viewer
  roles/cloudasset.viewer
  roles/serviceusage.apiKeysViewer
  roles/securitycenter.findingsViewer
  roles/containeranalysis.occurrences.viewer
  roles/accessapproval.viewer
  roles/essentialcontacts.viewer
  roles/policyanalyzer.activityAnalysisViewer
  roles/securitycentermanagement.securityCenterServicesViewer
  roles/browser
)

# Only grantable on an organization.
ORG_ROLES=(
  roles/accesscontextmanager.policyReader
)

SA_REGEX='^org-[a-f0-9]{24}@[a-z][a-z0-9-]{4,28}[a-z0-9]\.iam\.gserviceaccount\.com$'

# --------------------------------------------------------------------------- output

if [[ -t 1 ]]; then
  RED=$'\e[31m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; BOLD=$'\e[1m'; RESET=$'\e[0m'
else
  RED=; GREEN=; YELLOW=; BOLD=; RESET=
fi
info() { printf '%s\n' "$*"; }
ok()   { printf '%s✔%s %s\n' "$GREEN" "$RESET" "$*"; }
warn() { printf '%s!%s %s\n' "$YELLOW" "$RESET" "$*" >&2; }
err()  { printf '%s✘%s %s\n' "$RED" "$RESET" "$*" >&2; }
die()  { err "$*"; exit 1; }

FAILURES=()
fail() { FAILURES+=("$*"); err "$*"; }

# --------------------------------------------------------------------------- args

SA=""; PROJECTS_ARG=""; FOLDER=""; ORG=""; ASSUME_YES=0

for arg in "$@"; do
  case "$arg" in
    --sa=*)           SA="${arg#*=}" ;;
    --project=*)      PROJECTS_ARG="${arg#*=}" ;;
    --folder=*)       FOLDER="${arg#*=}" ;;
    --organization=*) ORG="${arg#*=}" ;;
    --yes|-y)         ASSUME_YES=1 ;;
    -h|--help)        sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)                die "Unknown argument: $arg (see --help)" ;;
  esac
done

[[ -n "$SA" ]] || die "--sa is required. Copy the full command from the Mitigata console."
[[ "$SA" =~ $SA_REGEX ]] || die "--sa '$SA' is not a Mitigata scanner service account. Copy it from the Mitigata console."

scope_count=0
[[ -n "$PROJECTS_ARG" ]] && ((scope_count++))
[[ -n "$FOLDER" ]] && ((scope_count++))
[[ -n "$ORG" ]] && ((scope_count++))
(( scope_count <= 1 )) || die "Pass only one of --project, --folder, --organization."

[[ -z "$FOLDER" || "$FOLDER" =~ ^[0-9]+$ ]] || die "--folder must be a numeric folder id."
[[ -z "$ORG" || "$ORG" =~ ^[0-9]+$ ]] || die "--organization must be a numeric organization id."

command -v gcloud >/dev/null || die "gcloud not found. Run this in Cloud Shell."
ACTIVE_ACCOUNT="$(gcloud config get-value account 2>/dev/null)"
if [[ -z "$ACTIVE_ACCOUNT" ]]; then
  # Cloud Shell asks "Authorize Cloud Shell" on the first credentialed call; make it now.
  gcloud auth print-access-token >/dev/null 2>&1 || true
  ACTIVE_ACCOUNT="$(gcloud config get-value account 2>/dev/null)"
fi
[[ -n "$ACTIVE_ACCOUNT" ]] || die "gcloud has no signed-in account. In Cloud Shell, click Authorize when asked; in an ephemeral or untrusted-repo session run 'gcloud auth login' first, then re-run this command."

# --------------------------------------------------------------------------- interactive scope

if (( scope_count == 0 )); then
  [[ -t 0 ]] || die "No scope given and no terminal for the menu. Pass --project, --folder or --organization."
  info ""
  info "${BOLD}What you (${ACTIVE_ACCOUNT}) can see:${RESET}"
  # Printed by hand: gcloud's table printer switches to "KEY: value" blocks when output is captured
  # or the terminal is narrow, which is unreadable for a list like this.
  orgs_tsv="$(gcloud organizations list --format='value(name.basename(),displayName)' 2>/dev/null || true)"
  # Top-level folders of each visible organization. Many organizations have none, and then the
  # folder option is not offered at all.
  folders_tsv=""
  while IFS=$'\t' read -r org_id _; do
    [[ -n "$org_id" ]] || continue
    org_folders="$(gcloud resource-manager folders list --organization="$org_id" \
      --format='value(name.basename(),displayName)' 2>/dev/null || true)"
    [[ -n "$org_folders" ]] && folders_tsv+="${org_folders}"$'\n'
  done <<< "$orgs_tsv"
  projects_tsv="$(gcloud projects list --filter="lifecycleState=ACTIVE" --sort-by=name,projectId --limit=101 \
    --format='value(name,projectId)' 2>/dev/null || true)"
  count_lines() { local n=0 line; while IFS= read -r line; do [[ -n "$line" ]] && ((++n)); done <<< "$1"; echo "$n"; }
  org_count="$(count_lines "$orgs_tsv")"
  folder_count="$(count_lines "$folders_tsv")"

  if [[ -n "$orgs_tsv$folders_tsv$projects_tsv" ]]; then
    row_fmt='  %-30.30s  %-12s  %s\n'
    printf "$row_fmt" "NAME" "TYPE" "ID"
    while IFS=$'\t' read -r id name; do
      [[ -n "$id" ]] || continue
      printf "$row_fmt" "$name" "Organization" "$id"
    done <<< "$orgs_tsv"
    while IFS=$'\t' read -r id name; do
      [[ -n "$id" ]] || continue
      printf "$row_fmt" "$name" "Folder" "$id"
    done <<< "$folders_tsv"
    shown=0
    while IFS=$'\t' read -r name id; do
      [[ -n "$id" ]] || continue
      (( ++shown > 100 )) && { info "  (first 100 projects shown)"; break; }
      printf "$row_fmt" "$name" "Project" "$id"
    done <<< "$projects_tsv"
  else
    info "  (nothing listed: you may lack resourcemanager.projects.list, or have no projects)"
  fi

  # Only offer scopes that exist for this account: no folders -> no folder option, no
  # organization (e.g. a personal account) -> projects only, and then no menu at all.
  options=(projects)
  (( folder_count > 0 )) && options+=(folder)
  (( org_count > 0 )) && options+=(organization)

  scope="projects"
  if (( ${#options[@]} > 1 )); then
    info ""
    info "${BOLD}What should Mitigata scan?${RESET}"
    for i in "${!options[@]}"; do
      case "${options[$i]}" in
        projects)     info "  $((i + 1))) One or more projects" ;;
        folder)       info "  $((i + 1))) Every project under a folder" ;;
        organization) info "  $((i + 1))) Every project in the organization" ;;
      esac
    done
    read -r -p "Choose 1-${#options[@]}: " choice
    [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#options[@]} )) || die "Invalid choice."
    scope="${options[$((choice - 1))]}"
  fi

  info ""
  case "$scope" in
    projects)
      current="$(gcloud config get-value project 2>/dev/null)"
      read -r -p "Project ids, comma-separated [${current}]: " PROJECTS_ARG
      PROJECTS_ARG="${PROJECTS_ARG:-$current}"
      [[ -n "$PROJECTS_ARG" ]] || die "No project given."
      ;;
    folder)
      default_folder=""
      (( folder_count == 1 )) && default_folder="$(printf '%s' "$folders_tsv" | cut -f1 | head -1)"
      read -r -p "Folder id (from the list above)${default_folder:+ [$default_folder]}: " FOLDER
      FOLDER="${FOLDER:-$default_folder}"
      [[ "$FOLDER" =~ ^[0-9]+$ ]] || die "Folder id must be numeric."
      ;;
    organization)
      default_org=""
      (( org_count == 1 )) && default_org="$(printf '%s' "$orgs_tsv" | cut -f1 | head -1)"
      read -r -p "Organization id (from the list above)${default_org:+ [$default_org]}: " ORG
      ORG="${ORG:-$default_org}"
      [[ "$ORG" =~ ^[0-9]+$ ]] || die "Organization id must be numeric."
      ;;
  esac
fi

# --------------------------------------------------------------------------- resolve projects

PROJECTS=()

list_folder_projects() {   # $1 = folder id; recurses into sub-folders
  local folder="$1" sub
  while read -r p; do [[ -n "$p" ]] && PROJECTS+=("$p"); done < <(
    gcloud projects list --filter="parent.type=folder AND parent.id=$folder AND lifecycleState=ACTIVE" \
      --format='value(projectId)' 2>/dev/null)
  while read -r sub; do [[ -n "$sub" ]] && list_folder_projects "$sub"; done < <(
    gcloud resource-manager folders list --folder="$folder" --format='value(name.basename())' 2>/dev/null)
}

if [[ -n "$PROJECTS_ARG" ]]; then
  IFS=',' read -r -a PROJECTS <<< "$PROJECTS_ARG"
elif [[ -n "$FOLDER" ]]; then
  gcloud resource-manager folders describe "$FOLDER" >/dev/null 2>&1 || die "Folder $FOLDER not found or you cannot see it."
  list_folder_projects "$FOLDER"
elif [[ -n "$ORG" ]]; then
  gcloud organizations describe "$ORG" >/dev/null 2>&1 || die "Organization $ORG not found or you cannot see it."
  while read -r p; do [[ -n "$p" ]] && PROJECTS+=("$p"); done < <(
    gcloud asset search-all-resources --scope="organizations/$ORG" \
      --asset-types=cloudresourcemanager.googleapis.com/Project \
      --query='state:ACTIVE' --format='value(additionalAttributes.projectId)' 2>/dev/null)
  if (( ${#PROJECTS[@]} == 0 )); then
    # Cloud Asset API may be off in the caller's project; fall back to what gcloud can list.
    while read -r p; do [[ -n "$p" ]] && PROJECTS+=("$p"); done < <(
      gcloud projects list --filter="lifecycleState=ACTIVE" --format='value(projectId)' 2>/dev/null)
  fi
fi

for p in "${PROJECTS[@]}"; do
  [[ "$p" =~ ^[a-z][a-z0-9-]{4,28}[a-z0-9]$ ]] || die "'$p' is not a valid project id."
done
(( ${#PROJECTS[@]} > 0 )) || die "No active projects found in the chosen scope."

# Organization that owns the projects (for org-only roles when scope is project/folder).
if [[ -z "$ORG" ]]; then
  ORG="$(gcloud projects get-ancestors "${PROJECTS[0]}" --format='value(id,type)' 2>/dev/null \
         | awk '$2=="organization"{print $1}')"
fi

# --------------------------------------------------------------------------- confirm

info ""
info "${BOLD}Mitigata GCP onboarding${RESET}"
info "  Running as      : $ACTIVE_ACCOUNT"
info "  Mitigata SA     : $SA"
if   [[ -n "$FOLDER" ]];   then info "  Scope           : folder $FOLDER (${#PROJECTS[@]} projects)"
elif [[ -n "$PROJECTS_ARG" ]]; then info "  Scope           : ${#PROJECTS[@]} project(s)"
else                            info "  Scope           : organization $ORG (${#PROJECTS[@]} projects)"
fi
info "  Projects        : ${PROJECTS[*]}"
info "  Roles           : ${RESOURCE_ROLES[*]} ${ORG:+${ORG_ROLES[*]} (on org $ORG)}"
info "  All roles are read-only. No API is enabled and nothing is created, changed or deleted."
info ""

if (( ! ASSUME_YES )); then
  [[ -t 0 ]] || die "Pass --yes to run without a terminal."
  read -r -p "Continue? [y/N] " yn
  [[ "$yn" =~ ^[Yy]$ ]] || die "Aborted."
fi

# --------------------------------------------------------------------------- helpers

MEMBER="serviceAccount:$SA"

grant() {   # $1 = projects|folders|organizations  $2 = id  $3 = role
  local kind="$1" id="$2" role="$3" out
  case "$kind" in
    projects)      out="$(gcloud projects add-iam-policy-binding "$id" --member="$MEMBER" --role="$role" --condition=None --quiet 2>&1 >/dev/null)" ;;
    folders)       out="$(gcloud resource-manager folders add-iam-policy-binding "$id" --member="$MEMBER" --role="$role" --condition=None --quiet 2>&1 >/dev/null)" ;;
    organizations) out="$(gcloud organizations add-iam-policy-binding "$id" --member="$MEMBER" --role="$role" --condition=None --quiet 2>&1 >/dev/null)" ;;
  esac
  if [[ $? -eq 0 ]]; then
    ok "$role on $kind/$id"
  else
    fail "$role on $kind/$id: $(tail -n1 <<< "$out")"
  fi
}

report_apis() {   # $1 = project id — read-only: lists which scanner APIs are already enabled
  local project="$1" enabled a missing=()
  if ! enabled="$(gcloud services list --enabled --project="$project" --format='value(config.name)' 2>/dev/null)"; then
    warn "Could not list enabled APIs on $project (needs serviceusage.services.list); skipping the report."
    return
  fi
  for a in "${APIS[@]}"; do
    grep -qx "$a" <<< "$enabled" || missing+=("$a")
  done
  ok "$project: $(( ${#APIS[@]} - ${#missing[@]} ))/${#APIS[@]} scanner APIs enabled"
  if (( ${#missing[@]} > 0 )); then
    info "    Not enabled (checks using them will show as \"Not scanned\"; Mitigata does not enable APIs):"
    for a in "${missing[@]}"; do info "      - $a"; done
  fi
}

# --------------------------------------------------------------------------- run

info "${BOLD}1/2 Granting read-only roles${RESET}"
if [[ -n "$FOLDER" ]]; then
  for r in "${RESOURCE_ROLES[@]}"; do grant folders "$FOLDER" "$r"; done
elif [[ -n "$PROJECTS_ARG" ]]; then
  for p in "${PROJECTS[@]}"; do
    for r in "${RESOURCE_ROLES[@]}"; do grant projects "$p" "$r"; done
  done
else
  for r in "${RESOURCE_ROLES[@]}"; do grant organizations "$ORG" "$r"; done
fi

if [[ -n "$ORG" ]]; then
  for r in "${ORG_ROLES[@]}"; do
    if ! gcloud organizations add-iam-policy-binding "$ORG" --member="$MEMBER" --role="$r" \
         --condition=None --quiet >/dev/null 2>&1; then
      # Optional: only the VPC Service Controls check needs it. Not a failure.
      warn "$r on organizations/$ORG not granted (needs an organization admin). The VPC Service Controls check will be skipped."
    else
      ok "$r on organizations/$ORG"
    fi
  done
else
  warn "Projects have no organization; VPC Service Controls check will be skipped."
fi

info ""
info "${BOLD}2/2 Checking which scanner APIs are enabled (read-only)${RESET}"
for p in "${PROJECTS[@]}"; do report_apis "$p"; done

# --------------------------------------------------------------------------- summary

info ""
if (( ${#FAILURES[@]} == 0 )); then
  ok "${BOLD}Done.${RESET} Return to the Mitigata console and click \"Verify\"."
  exit 0
fi

err "${BOLD}Finished with ${#FAILURES[@]} error(s):${RESET}"
for f in "${FAILURES[@]}"; do err "  $f"; done
info ""
info "Most errors mean $ACTIVE_ACCOUNT lacks permission. You need, on each project/folder/organization in scope:"
info "  - resourcemanager.*.setIamPolicy  (e.g. Project IAM Admin / Folder Admin / Organization Admin)"
info "Fix and re-run the same command; it is safe to repeat."
exit 1
