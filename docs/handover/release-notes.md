# Release notes

- **Audience:** university administration, staff trainers, the operator.
- **Scope:** the three most recent main releases and the open pull requests that are not released.
  Built from `git log` and pull request titles/descriptions.
- **Applies to release `ec2a7ff`** (current production).

Which of these commits were each deployed to production, and when, is recorded in the operator's
private release record; deployment dates are **not verified** in this repository.

## Release candidate — guided certificate issuance and the university admission-letter format

Not deployed. Built on `ec2a7ff`. **No new migrations (30 in total), so this is an image-only
release and the image-only rollback rule applies unchanged.**

- **#72 Guided certificate issuance in five steps.** `/admin/official-records?tab=documents` opens
  **Issue Certificate** for `TRANSCRIPT`, `PROVISIONAL`, `CHARACTER` and `MIGRATION` with a step
  tracker: Select Student → Select Certificate Type → Generate or Upload PDF → Review → Approve and
  Issue. Visible fields: certificate number, student name, registration number, nationality (only
  when recorded), course name, course level, school/department, certificate type and issue date;
  authority reference and template sit under Advanced details. Web only — no API, permission or
  database change. The student's `REVIEW_COMPLETED` request of the same type is still required, the
  preparer still cannot approve or issue, and **"Generate PDF" stays disabled for all four types**
  because the university has not supplied approved wording. Upload-based issuance is unchanged.
- **#73 University admission-letter format with the QR inside the letter.** One A4, one-page, Times
  serif format for every course: letterhead, date, Letter Regd No., recipient and nationality,
  programme details (name, level, duration, registration number, session), enrolment and welcome
  text, QR with its scan instruction, blank signature/seal space above **Admission Director**, and
  the navy footer. Names outside Latin-1 fall back to embedded Noto Sans. The letter's 43-character
  credential is now created at **preparation** and rendered into the PDF before the PDF is hashed,
  so the approver approves the exact bytes including the QR; the database already forbids changing
  a credential once set, and public checks still answer only for `ISSUED`, `REVOKED` and
  `SUPERSEDED` documents. Uploaded PDFs are still stored byte-for-byte. The sample's National ID
  line and signature/seal images are deliberately **not** reproduced.
- **#74 Recent activity removed from the admin dashboard** (university request). The dashboard ends
  with the totals, records strip, enrolment, workspace navigator and pending work. The API still
  returns the feed to accounts holding the audit permission; staff read the full history in the
  audit log.

## `ec2a7ff` — admission letters, admin navigation and the fee schedule (current production)

Merged 24 November 2026. Adds migrations `20261201090000_examination_schedule`,
`20261202090000_migration_certificate_type` and `20261203090000_student_nationality`
(30 in total).

- **#71 Guided admission-letter issuance** with a generated or uploaded PDF, and recorded PDF
  provenance so a generated letter is never presented as signed.
- **#67 Collapsible, grouped admin sidebar.** **#68 One academic-session filter for the whole
  dashboard** (kept in the URL, so reloads and shared links keep the selection).
- **#69 University fee schedule in rupees:** Examination ₹1,500, Re-examination ₹2,500,
  Certificate ₹3,500. Display and form defaults only — it creates no obligation and enables no
  collection; re-exam charges still come from the activated, versioned fee rule.
- **#70 Searchable department picker** in the course form.
- **#66 Verification no longer discloses import time as the registration date.**
- **#65 Emergency staff reset invalidates stale links.** **#64 University handover documentation.**
- Also included: #60 dashboard workload and reports, #61 staff account management, #62 subject-wise
  timetable, #63 official issuance of migration certificates.

## `916b07c` — homepage verification statuses and document QR delivery

Merged 22 November 2026. No new migrations (27 in total).

- **#58 Homepage verification — recorded statuses only, activation procedure.** The public
  registration result is titled and coloured by its recorded status (ACTIVE, COMPLETED, SUSPENDED,
  REVOKED); a suspended or revoked registration is never shown as currently valid. The legend no
  longer lists "Expired", which the system never records. Documents the production activation and
  withdrawal procedure (disable with a superseding policy, not Withdraw).
- **#59 QR verification codes for issued admission letters and certificates.** Students see a
  scannable QR of their own issued documents in My Documents. Staff with `certificates.issue` retrieve
  an issued document's QR (`POST /official-documents/:id/verification-link`, audited
  `VERIFICATION_LINK_VIEWED`, token never logged) to print or attach it. Revoked, unissued, or
  withdrawn-policy documents return no link. The logger redacts `verificationUrl`.

## `21d9146` — communication and public verification

Merged 22 November 2026. Adds migrations `20261128090000_communication` and
`20261129090000_result_verification_token` (27 in total).

- **#56 Chat & Communication.** Student messages (`/student/messages`, `/admin/messages`),
  verification queries from students and the public (`/verify/support`, reference + one-time access
  code), in-app notifications. ADR-0025.
- **#55 Public verification portal.** Anonymous checks under approved disclosure policies for all four
  services, code-fixed field allowlists, credential-gated PDFs and marksheets, result QR credentials,
  no enumeration oracle. ADR-0024.
- **#54 Registration selection in the academic session filter** (staff student list).
- **#57 Verification integration follow-up.** Marksheet QR links route to `/results`; the registration
  sign-in prompt follows each course's latest approved policy; roll-number validation; public support
  accepts student-session CSRF tokens.

## `0071bdb` — student portal and admin workspace reorganisation

Merged 22 November 2026 (00:32 IST). 25 migrations at this commit.

- **#51 Student portal simplification (university request).** Simplified student navigation and pages;
  student uploads of academic and identity files (ADR-0023).
- **#52 Admin workspace reorganisation.** The navigation groups used in this handover (Admission,
  Certificates, Course Management, … Settings & Administration); document shortcuts open the matching
  Official records type; Staff Users & Roles roster for Super Admins.
- **#53 Student portal sub-navigation.** Course Details, Update My Details, Apply for Exam, Apply for
  Re-exam, Login to Exam Panel, View Result.

## Merged, deploys with the next release

| PR  | Title                                            | Migration | Notes                                                                                                                    |
| --- | ------------------------------------------------ | --------- | ------------------------------------------------------------------------------------------------------------------------ |
| #72 | Guided certificate issuance in five steps        | none      | Web only; certificate PDF generation stays disabled until the university supplies approved wording for the four types    |
| #73 | University admission-letter format with the QR   | none      | Credential created at preparation and printed in the PDF before hashing; public checks unchanged (issued documents only) |
| #74 | Recent activity removed from the admin dashboard | none      | Dashboard rendering only; the API still returns the feed to accounts with the audit permission                           |

Other open PRs not part of this handover: #47 (Razorpay plan), #49 (Razorpay test-mode pilot),
#50 (homepage verification guidance).
