# Mitigata GCP onboarding

Grants Mitigata's per-organisation scanner service account **read-only** access to your
Google Cloud projects, so Mitigata can run cloud security posture checks.

You create **no** service account and **no** key. The script only:

1. enables the read-only APIs the scanner uses on each project you choose, and
2. adds read-only IAM role bindings for the Mitigata service account shown in your console.

## Run it

Open the **Connect GCP** screen in the Mitigata console, click **Open Cloud Shell**, then paste the
command it shows (click **Authorize** if Cloud Shell asks):

```bash
curl -fsSL https://raw.githubusercontent.com/subrat1911/gcp-onboarding/main/setup.sh -o mitigata-gcp-setup.sh \
  && bash mitigata-gcp-setup.sh --sa=org-<your-id>@<mitigata-project>.iam.gserviceaccount.com
```

Read the script first if you like — it is short and only enables APIs and adds read-only role bindings.

With no scope flag the script asks what to share. To skip the menu:

| Flag | Shares |
|---|---|
| `--project=a,b` | the listed projects |
| `--folder=FOLDER_ID` | every project under the folder (and ones created later) |
| `--organization=ORG_ID` | every project in the organization (and ones created later) |

Options: `--services=a.googleapis.com,...` (enable only these APIs), `--skip-apis`, `--yes`.

Run it as a user who can grant IAM roles and enable APIs on the chosen scope
(e.g. Project IAM Admin + Service Usage Admin, or Owner). It is safe to re-run.

Then return to the console and click **Verify**.

## What is granted

All roles are read-only: `roles/viewer`, `roles/browser`, `roles/iam.securityReviewer`,
`roles/cloudkms.viewer`, `roles/cloudasset.viewer`, `roles/serviceusage.apiKeysViewer`,
`roles/securitycenter.findingsViewer`, `roles/securitycentermanagement.securityCenterServicesViewer`,
`roles/containeranalysis.occurrences.viewer`, `roles/accessapproval.viewer`,
`roles/essentialcontacts.viewer`, `roles/policyanalyzer.activityAnalysisViewer`, and — only if you
are an organization admin — `roles/accesscontextmanager.policyReader` on the organization.

## Revoking access

Remove the Mitigata service account's role bindings from the project, folder or organization
(IAM & Admin → IAM). Access stops immediately.
