# Google Play: putting The School Manager on the store, step by step

Everything to do, in the order to do it, with every answer Play Console asks
for ready to paste. How the app is built is in `mobile/README.md`; why it looks
the way it does is in `docs/OFFLINE-AND-ANDROID-PLAN.md`.

**How long it takes.** Steps 1 to 6 take an afternoon. Then Google requires a
**closed test with at least 12 testers for 14 days in a row** (your developer
account is a personal one, made after November 2023), and a review of a few
days after that. Plan for about **three weeks** from the first upload to the app
being public.

| Step | What | Who |
|---|---|---|
| 1 | Bring the live database up to date | you, in Supabase |
| 2 | Put the website's new pages online | you, in Cloudflare |
| 3 | Make the upload key and tell GitHub about it | you, once |
| 4 | Build the signed app bundle (`.aab`) | GitHub, one click |
| 5 | Make the demo school Google's reviewer signs in to | you, in Supabase and the app |
| 6 | Create the app in Play Console, fill in every form, declare trader status | you, using the answers below |
| 7 | The closed test: 12 testers, 14 days | you and your testers |
| 8 | Apply for production, and release | you |
| 9 | Every later update | you, 10 minutes |

---

## 1. Bring the live database up to date (do this first, it is urgent)

On 5 December 2026 the live database (`gtknkvcbjiuuwgndkztc`) did not have
migration 0157. The live website already runs the code that needs it, so until
it is pasted **owners and principals cannot take fees, record expenses or admit
pupils on the website**, and the Android app cannot work offline. This release
adds two more, 0158 and 0159: the app and the database check that they match,
and errors in the app reach you in the console.

**Do this before you merge anything in step 2.** From this release on, the
website's production build asks the live database whether it is ready for the
new code, and stops if it is not. Merging first does no harm (the website
already online stays as it is, and the build log names the files to paste),
but nothing new goes online until the database is updated.

1. Open <https://supabase.com/dashboard>, sign in with the account that owns
   the live project, and open the project whose URL starts
   `https://gtknkvcbjiuuwgndkztc`.
2. Left menu, **SQL Editor**, **New query**.
3. Open `supabase/repair/detect.sql` from this repository (on GitHub: the file,
   then **Raw**), copy all of it, paste it into the editor, press **Run**.
   It only reads. Every row says `present` or `MISSING`, and a MISSING row's
   **action** column names the file to run.
4. For every MISSING row, from the top down, run the file its action column
   names: New query, paste the **whole** file, **Run**, and wait for it to
   finish before the next. "Success. No rows returned" is right. If one fails,
   stop and send the error; nothing from that file was written, because each
   file runs as one transaction. The newest ones are also in `supabase/bundles/`
   under friendlier names, with the same content, and pasting a bundle is the
   simplest way:
   - 0155 and 0156: `56_three_plans_and_paying_first.sql` (one paste for both)
   - 0157: `57_the_work_goes_on_without_the_internet.sql`
   - 0158 and 0159: `58_the_app_and_the_database_keep_in_step.sql` (one paste for both)

   Pasting a bundle that is already in changes nothing, so when in doubt,
   paste 56, 57 and 58 in that order.

   **If Supabase shows "Potential issue detected"** about Row Level Security,
   press **Run without RLS**, never **Run and enable RLS**. That button adds a
   line of its own to the end of the file, which is what caused the
   `relation "the" does not exist` error on 5 December (the editor misread a
   sentence inside the file as a table name). The files are now checked for
   anything that sets the warning off, so it should not appear; every table
   they create has its security switched on inside the file itself.
5. Run `detect.sql` again. Every row should now say `present`.
6. Run `supabase/verify.sql` the same way. Every row should say PASS. Rows
   that say ACTION NEEDED about your billing details or the Windows installer
   are the two jobs in the README's "Two things only a human can do", and do not
   stop the app. A FAIL row names the bundle that puts it right.
7. On the website, sign in as an owner and take a test fee payment. It should
   go through and print a receipt. Reverse it afterwards.

## 2. Put the website's new pages online

Google opens two pages on the website: the **privacy policy** and the **account
deletion page**. On 5 December 2026 `https://theschoolmanager.site/privacy`
answered **404 Not Found**, because the marketing site was last uploaded before
the page was added. A privacy policy URL that does not open is one of the
commonest reasons an app is rejected.

The marketing site is deployed separately from the app (`docs/DEPLOY.md`,
"Deploying the marketing site").

**First, merge the changes into `main`** (this is also needed for step 4). On
GitHub, open the repository; a yellow bar offers the branch
`claude/adoring-goldberg-eucj36`: **Compare & pull request**, **Create pull
request**, then **Merge pull request**, **Confirm merge**. (No bar: **Pull
requests**, **New pull request**, base `main`, compare
`claude/adoring-goldberg-eucj36`.)

- **If the site's Cloudflare project is connected to GitHub:** Cloudflare
  rebuilds by itself after the merge. Wait two minutes.
- **If you uploaded it by hand:** Cloudflare dashboard, **Workers & Pages**,
  the site's project, **Create deployment** (or **Upload assets**), and upload
  the whole `site/` folder from this repository after merging.

Then check, in a browser on your phone:

- <https://theschoolmanager.site/privacy> opens the privacy policy.
- <https://theschoolmanager.site/delete-account> opens "Delete your account"
  and shows `muabdullah9987@gmail.com`.

Do not go on to step 6 until both open.

## 3. Make the upload key and tell GitHub about it (once)

The upload key proves an upload came from you. Google signs the copy phones
install with its own key (Play App Signing), so if this key is ever lost,
Google support can reset it; but keep it, and its passwords, somewhere safe.

**On your computer.** Android Studio includes `keytool`. On Windows, open
PowerShell and run (one line):

```bash
& "C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe" -genkeypair -v -keystore upload.jks -alias upload -keyalg RSA -keysize 4096 -validity 10000
```

On a Mac or Linux with Java installed:

```bash
keytool -genkeypair -v -keystore upload.jks -alias upload -keyalg RSA -keysize 4096 -validity 10000
```

It asks for a password (use a long one, and write it down) and your name; the
other questions can be left blank. It writes `upload.jks`. Keep a copy off your
computer (a USB stick, or your password manager).

Turn the key into text that GitHub can store. Windows PowerShell:

```bash
[Convert]::ToBase64String([IO.File]::ReadAllBytes("upload.jks")) | Set-Content -NoNewline upload.b64.txt
```

Mac or Linux:

```bash
base64 -w0 upload.jks > upload.b64.txt
```

**In GitHub**, open the repository, **Settings**, **Secrets and variables**,
**Actions**.

Tab **Secrets**, **New repository secret**, four times:

| Name | Value |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | everything inside `upload.b64.txt` |
| `ANDROID_KEYSTORE_PASSWORD` | the password you chose |
| `ANDROID_KEY_ALIAS` | `upload` |
| `ANDROID_KEY_PASSWORD` | the same password (keytool uses one for both unless you chose two) |

Tab **Variables**, **New repository variable**, twice. These are the same two
values the website uses, and both are public by design (the database's own
rules protect the data):

| Name | Value |
|---|---|
| `VITE_SUPABASE_URL` | `https://gtknkvcbjiuuwgndkztc.supabase.co` |
| `VITE_SUPABASE_ANON_KEY` | the long `SUPABASE_ANON_KEY` value in `site/config.js` |

Delete `upload.b64.txt` afterwards. Never commit `upload.jks` to the repository.

## 4. Build the signed app bundle

1. Make sure the changes are merged into `main` (step 2).
2. GitHub, **Actions**, **Android app** in the list on the left, **Run
   workflow**, branch `main`, **Run workflow**.
3. Wait about ten minutes for a green tick. Open the run, scroll to
   **Artifacts**, download `school-manager-android-1.0.0-aab`, and unzip it.
   Inside is `app-release.aab`: that is what you upload.

The version comes from `"version"` in `web/package.json` (1.0.0 now), and
`mobile/package.json` must say the same. For later releases see step 9.

If the run fails at "A release names its version and has the school database
settings" or "The upload key is missing", a variable or a secret from step 3 is
missing or misspelt. If it fails at "Build the web app for the phone" with
**live database check**, the database is behind this version of the app: paste
the bundles the message names (step 1), then run the workflow again.

## 5. The demo school for Google's reviewers

The app is sign-in only. Google rejects a sign-in-only app if its reviewer
cannot sign in, so you give them a login to a demo school with invented
records.

1. **Make the school.** Sign in to the operator console on the website,
   **Add a school**:
   - School name: `Demo School`
   - Pupils: `225`
   - Free trial: `180` days (the most it allows; that covers the closed test
     and the review, and while the school is on its trial its invented records
     can be wiped from Settings if you ever want to start again)
   - Leave the price empty.
   Press save. The next screen gives the school its **owner login**. Use an
   email you can read, for example a `+play` address of your Gmail
   (`muabdullah9987+play@gmail.com`, which arrives in your normal inbox), and a
   long password. Write both down: they go under App access in step 6c.
2. **Fill it with invented records.** The files in `supabase/sim/paste/` fill a
   school with two years of realistic use, through the app's own functions. In
   **each** of the 13 files, change the one marked line near the top to
   ```sql
   set local "sim.school" = 'Demo School';
   ```
   then paste and run them in the SQL Editor in order, `1_` to `13_`, the whole
   file each time, waiting for each to finish (some take minutes). The last one
   says whether it worked. They add about 110 MB; if the project is on
   Supabase's free plan (500 MB), check the database size first (**Project
   Settings**, **Usage**, or the **Database** page).
   A lighter alternative, if space is short: sign in as the demo owner and add
   two classes, ten pupils and a week of fees and attendance by hand.
3. **Tidy the names.** The seed fills in an invented school profile. Sign in as
   the demo owner, **Settings**, **School profile**, and set **Short name** to
   `Demo School` too, so the reviewer sees one name everywhere.
4. **Try the login yourself** on the website, and on the phone once the closed
   test is running (step 7). The dashboard should show the school with records.
   Before the trial runs out (180 days), extend it from the operator console,
   or the reviewer of a later update would meet a locked school.

## 6. Create the app in Play Console

Open <https://play.google.com/console> and sign in with your developer account.

### 6a. Create app

**Home**, **Create app**:

| Field | Answer |
|---|---|
| App name | `The School Manager` |
| Default language | English (United Kingdom), en-GB |
| App or game | App |
| Free or paid | Free (this cannot be changed to paid later; it does not need to be) |
| Declarations | tick both: the Developer Program Policies and US export laws |

Press **Create app**. On the app's page, leave **Play App Signing** on (the
default).

### 6b. Store listing

Left menu, **Grow users**, **Store presence**, **Main store listing**:

**App name:** `The School Manager`

**Short description** (80 characters at most):

> Fees, attendance and results for Pakistani schools, online or offline.

**Full description:**

> The School Manager runs a Pakistani school's day: the register, fees and
> receipts, marks and result cards, admissions, and the parent portal. It keeps
> working when the internet does not.
>
> FOR THE OFFICE
> • Take fees and print the receipt, for one child or a whole family at once
> • See who has paid, who owes, and arrears month by month
> • Record expenses and keep the day book
> • Admit new pupils, with brothers and sisters linked and the admission fee taken
>
> FOR TEACHERS
> • Mark the daily register or subject attendance in seconds
> • Enter exam and test marks, and the results work themselves out
> • Your classes, tests to mark and birthdays on one screen
> • Check in at the gate by scanning the school's QR poster
>
> FOR PARENTS
> • One login for the whole family
> • Fees due, attendance and test results for each child
>
> WORKS OFFLINE
> Registers, marks, fee collection, expenses and admissions keep working with no
> connection for up to seven days. A receipt printed offline is final: each phone
> holds its own block of receipt numbers, so two phones never print the same one.
> Everything is sent when the connection returns, and every other device sees it.
>
> SAFE BY DESIGN
> • Every change is recorded with who made it and when
> • Nothing is deleted: a mistake is corrected with a reversal
> • Each school's records are kept apart by the database itself
> • The school can download a complete copy of its records at any time
>
> The app is for schools that use The School Manager. Your school gives you your
> login.

**Graphics:**

| Field | File in this repository |
|---|---|
| App icon (512 x 512) | `mobile/store/icon-512.png` |
| Feature graphic (1024 x 500) | `mobile/store/feature-graphic.png` |
| Phone screenshots (2 to 8) | all six in `mobile/store/screenshots/`, in their numbered order. Each carries its caption in English above the screen, so nothing needs typing here |
| 7-inch and 10-inch tablet screenshots | optional; leave empty |

Press **Save**.

**Store settings** (left menu, **Store presence**, **Store settings**):

| Field | Answer |
|---|---|
| App category | Education |
| Tags | School management, Education administration (pick the closest offered) |
| Email address | `muabdullah9987@gmail.com` |
| Phone number | optional; `+92 333 1663011` if you want it public |
| Website | `https://theschoolmanager.site` |

### 6c. App content (every declaration)

Left menu, **Policy and programs**, **App content**. Each item opens a short
form; the answers:

| Declaration | Answer |
|---|---|
| **Privacy policy** | `https://theschoolmanager.site/privacy` |
| **Ads** | No, my app does not contain ads |
| **App access** | All or some functionality is restricted. **Add instructions**: name `Demo school owner`; username and password from step 5; "Any other information": `A demo school with invented records. Sign in on the first screen with this email and password. The Account button at the bottom of the menu has the privacy policy and account deletion.` Tick "No other information is required to access my app". |
| **Content rating** | Start questionnaire. Email: `muabdullah9987@gmail.com`. Category: **All other app types** (or "Utility, Productivity, Communication or Other"). Violence, sexuality, language, controlled substances, gambling: **No** to every question. "Does the app allow users to interact or exchange content with other users?" **No** (there is no chat; the school enters its own records). "Does the app share the user's current physical location with other users?" **No** (check-in location goes to the school's records only). "Does the app allow users to purchase digital goods?" **No**. Expect a rating of Everyone / 3+. |
| **Target audience and content** | Age groups: **18 and over** only. "Could your app unintentionally appeal to children?" **No**. (Staff and parents use it; pupils never sign in.) |
| **News app** | No |
| **Government app** | No |
| **Financial features** | My app does not provide any financial features (it keeps a school's fee records and moves no money) |
| **Health** | My app does not have any health features |
| **Advertising ID** | No, my app does not use advertising ID |
| **Data safety** | section 6d |

### 6d. Data safety

**Data collection and security:**

| Question | Answer |
|---|---|
| Does your app collect or share any of the required user data types? | Yes |
| Is all of the user data collected by your app encrypted in transit? | Yes |
| Which of the following methods of account creation does your app support? | **Username and password** (logins are made by the school, including from inside the app) |
| Delete account URL | `https://theschoolmanager.site/delete-account` |
| Do you provide a way for users to request that some or all of their data is deleted, without requiring them to delete their account? | Yes (through their school, or by writing to us; see the privacy page) |

**Data types.** Tick these. For every one: **Collected** yes, **Shared** no
(Supabase and Cloudflare are service providers, which Google does not count as
sharing), **Processed ephemerally** no, **Required** (users cannot turn it
off), and the purposes in the right-hand column. Never advertising. Analytics
appears only on the two error-report rows, because that is the purpose Google's
form uses for finding and fixing crashes; nothing in the app measures how
people use it.

| Data type | Purposes |
|---|---|
| Personal info: Name | App functionality, Account management |
| Personal info: Email address | App functionality, Account management |
| Personal info: User IDs | App functionality, Account management |
| Personal info: Phone number | App functionality |
| Personal info: Other info (B-Form and CNIC numbers, dates of birth) | App functionality |
| Financial info: Other financial info (fees billed and paid) | App functionality |
| Location: Approximate location | App functionality |
| Location: Precise location | App functionality (staff check-in, only where the school checks location, only at that moment) |
| Photos and videos: Photos | App functionality (a pupil's or teacher's photo, if the school adds one) |
| App activity: Other user-generated content (registers, marks, notes the school types) | App functionality |
| App activity: Other actions (who changed what, and when) | App functionality, Fraud prevention, security and compliance |
| Device or other IDs (an id the app makes for itself) | App functionality, Fraud prevention, security and compliance |
| App info and performance: Crash logs (what went wrong when a screen broke) | Analytics |
| App info and performance: Diagnostics (the app's version and build, the browser or phone it ran in) | Analytics |

The two error-report rows are what the app sends when something goes wrong
(web/src/lib/errorReport.ts, migration 0159, the console's **App errors**
tab). It sends nothing anybody typed, the database removes anything that
looks like an email address, a phone or CNIC number or a sign-in code, and a
report records the school and the role but not the person. The privacy page
says the same under "What is kept".

Not collected: messages, contacts, calendar, files and docs, audio, health and
fitness, web browsing, other app performance data, advertising IDs.

Press **Save**, then **Submit** on the summary.

### 6e. Countries

**Production**, **Countries / regions**: add Pakistan (and any others you sell
in). You can do this now or at step 8.

### 6f. Trader status (once, for the whole developer account)

Google asks every developer account to declare whether it is a **trader**, by
**1 February 2027**. Play Console shows it as a banner, **Declare your trader
status**, **Get started** (also under **Manage account**). Until it is done,
Google may block updates and, after the deadline, remove the account's apps.

Schools pay for The School Manager, which is commercial activity, so the
honest answer is **Trader**. Google treats declaring "non-trader" to avoid the
checks as a policy violation that can suspend the account. As a trader on a
personal account, Google verifies the details and shows a contact phone number
(and, from March 2027, an address) on the app's store page. The declaration
covers every app on the account, not only this one. Google's own page:
<https://support.google.com/googleplay/android-developer/answer/17594752>.

## 7. The closed test: 12 testers, 14 days

1. Left menu, **Test and release**, **Testing**, **Closed testing**, **Create
   track** (or use the "Alpha" track), name it `Pilot schools`.
2. **Testers**: the simplest way is a Google Group. Create one at
   <https://groups.google.com> (for example `school-manager-testers`), add the
   testers' Gmail addresses, and enter the group's address here. Or paste the
   email addresses directly. Aim for **15 or more**, so one dropping out does
   not take you below 12.
3. **Create new release**, upload `app-release.aab` from step 4. Release name
   `1.0.0`. Release notes:
   > First release: fees, attendance, marks and the parent portal, working with
   > or without the internet.
4. **Next**, **Save and publish**. Google reviews the first closed release
   (usually a day or two, sometimes up to a week).
5. Once it is approved, copy the **opt-in link** from the track's Testers tab
   and send it to every tester. Each must open it **on their phone with the
   Gmail account you added**, press **Become a tester**, then install the app
   from the Play Store link on that page.
6. **Who the testers should be:** staff and parents at your pilot schools are
   the best, because they have real logins. Anyone else needs a login: make
   them teacher or parent logins in the demo school (Settings, Users & Roles;
   or Students, a child, "Give this family a login").
7. **For 14 days in a row**, at least 12 must stay opted in. Ask them to open
   the app every day or two and to run the checklist in `mobile/README.md`
   (especially the offline steps). Google looks at whether testers actually
   used the app, not only at the number.
8. Collect what they found. Fix anything real, and upload a new version to the
   same track (step 9) during the test; that does not restart the 14 days.

## 8. Apply for production, and release

1. After 14 days: **Dashboard**, **Apply for production**. Google asks about the
   test: how you recruited testers, how many used it, what they reported and
   what you changed. Answer plainly from what you collected in step 7.
2. Google answers in about a week (often sooner).
3. When access is granted: **Test and release**, **Production**, **Create new
   release**, **Add from library** (the same bundle), release notes as above,
   **Next**, **Save and publish**. The review of a production release takes a
   few hours to a few days.
4. The app is live. Its page is
   `https://play.google.com/store/apps/details?id=site.theschoolmanager.app`.

## 9. Every later update

1. On the phone, run the checklist in `mobile/README.md`.
2. Set `"version"` in `web/package.json` and `mobile/package.json` to the next
   number, the same in both (`1.0.1`, then `1.0.2`, or `1.1.0` for something
   bigger). Google refuses a version code it has seen; the build works it out
   from the version (`1.0.1` is `10001`). If the release needs new database
   bundles, paste them first: the build checks.
3. Merge to `main`, then GitHub, **Actions**, **Android app**, **Run
   workflow**, or tag it: `git tag android-v1.0.1 && git push origin android-v1.0.1`.
4. Download the `.aab` and upload it in Play Console, to the closed track first
   if you want testers to see it, then to Production.
5. If the screens changed, run `node scripts/shoot-play-store.mjs` (it says
   how) and replace the screenshots.
6. If the app starts collecting anything new, add it to section 6d **and** to
   the privacy page before the release, not after.

---

## Why the app will pass review: what was checked

These are the reasons apps like this one are commonly rejected, and where each
is handled. Recheck the list when something changes.

| Reason apps are rejected | Here |
|---|---|
| Targets an old Android version | Built for API 36 (Android 16), the level Google requires from 31 August 2026; runs on Android 7 and later |
| 16 KB memory page size (Android 15 and later) | The app has no native libraries, so the rule does not apply |
| Edge-to-edge display on Android 15 and later | Capacitor 8 keeps the screens clear of the status bar, the navigation bar and the keyboard |
| Privacy policy missing, or its link broken | On the website, linked from the store listing, the sign-in screens and the Account page. **Must open (step 2)** |
| No way to delete an account | Account page, "Ask for my account to be deleted", and `https://theschoolmanager.site/delete-account`, which names the app, gives the steps, and says what is deleted and what is kept |
| Reviewer cannot sign in | The demo school (step 5), given under App access |
| Taking payment outside Google Play | The app shows no price, plan, bank details, trial offer, "I have paid" or discount code, and no link to the website's pricing. Signup and the operator console are not in the app. Checked by `web/src/native/playRules.test.tsx` |
| A website in a wrapper | The screens ship inside the app and work offline, with native printing, sharing, the back button and network status |
| Permissions not explained | Camera and location only for staff check-in, asked at that moment after the screen explains why; no background location, no storage, contacts, SMS or phone permissions |
| Data safety form disagrees with the app | Section 6d matches the merged manifest and the privacy page |
| Content for children | Target audience 18 and over; pupils never sign in |
| Backups copying receipt numbers to a new phone | Android backup and device transfer are switched off for the app |
