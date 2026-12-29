# Building Wiki.js images

How to build the production image from a Windows checkout through WSL and Docker Desktop, in two
modes:

- **`local`**: builds the image and runs it on your machine with its own PostgreSQL and a mail inbox,
  preloaded with test configuration.
- **`ecr`**: builds the image and pushes it to Amazon ECR, to be pulled by an EC2 instance.

Both are one command: `bash dev/build/build.sh <mode>`, run from WSL in the repo root.

## Quick start: a local test wiki on WSL

From nothing to a running wiki at http://localhost:8080. Each step links to the details further down.

1. **Install WSL 2** (PowerShell, as administrator): `wsl --install -d Ubuntu`, reboot, and create
   your Linux user when Ubuntu first opens. If WSL is already installed, run `wsl --update` and check
   that `wsl -l -v` shows `VERSION 2`.
2. **Give WSL enough memory** for the frontend build: create `C:\Users\<you>\.wslconfig` with
   `memory=10GB` and `swap=8GB` under `[wsl2]` (see [Windows](#windows)), then `wsl --shutdown`.
3. **Install Docker Desktop**, then in its settings turn on **General → Use the WSL 2 based engine**
   and **Resources → WSL Integration** for Ubuntu. Don't install Docker inside Ubuntu as well.
4. **Check Docker from WSL.** Open Ubuntu and run `docker version`. It must list both a Client and a
   Server; if the Server is missing, Docker Desktop isn't running or WSL Integration is off.
5. **Get the code** where you normally keep it on Windows (for example clone it to your Desktop with
   Git for Windows or your IDE). From Ubuntu it is under `/mnt/c/...`:
   ```sh
   cd /mnt/c/Users/<you>/Desktop/<checkout>
   ```
6. **Build and start the stack:**
   ```sh
   bash dev/build/build.sh local
   ```
   The first run downloads the Node and PostgreSQL images, builds the frontend and runs every
   migration, so allow 10–15 minutes. Later runs are much faster.
7. **Open the wiki** at http://localhost:8080 and sign in as `admin@example.com` / `localadmin`. Mail
   the wiki sends lands in the inbox at http://localhost:8026, once **Admin → Mail** is set to host
   `mailpit`, port `1025`, TLS off, no credentials.

After that:

- **Test a change:** edit the checkout from Windows as usual, then run `bash dev/build/build.sh local`
  again (add `--skip-ui` when only `backend/` changed). Your test data is kept.
- **Stop it:** `bash dev/build/build.sh down`. **Start over with an empty wiki:**
  `bash dev/build/build.sh reset`, then `local`.
- **Test against real content:** drop a database snapshot in `dev/build/local/seed/db/` before the
  first run; see [Database snapshots](#database-snapshots-devbuildlocalseeddb).
- **Something failed:** see [Troubleshooting](#troubleshooting).

You don't need Node, npm or PostgreSQL in WSL, and nothing from the AWS sections below.

## Quick start: push an image to Amazon ECR

From a working local setup to an image in ECR. Do steps 1–4 of the local quick start first (WSL,
memory, Docker Desktop, `docker version`). The details are under [WSL](#wsl-only-needed-for-ecr) and
[Mode 2](#mode-2-push-to-amazon-ecr).

1. **Get access from an AWS administrator.** They create the `wiki` repository and give you push
   rights to it, once ([`AWS-IAM.md`](./AWS-IAM.md) sections 1 and 2). Ask them for the account ID,
   the region, and whether you sign in through IAM Identity Center (SSO) or with access keys.
2. **Install the AWS CLI v2** in Ubuntu:
   ```sh
   sudo apt update && sudo apt install -y unzip
   curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o awscliv2.zip
   unzip -q awscliv2.zip && sudo ./aws/install && rm -rf aws awscliv2.zip
   ```
3. **Sign in to AWS.**
   - **SSO:** `aws configure sso` (name the profile e.g. `wiki`), then `export AWS_PROFILE=wiki` (add
     it to `~/.bashrc` to keep it) and `aws sso login`. Run `aws sso login` again whenever the session
     expires.
   - **Access keys:** `aws configure`, entering the key pair and the region.

   Check with `aws sts get-caller-identity` and
   `aws ecr describe-repositories --repository-names wiki --region <region>`.
4. **Let Docker push with your AWS sign-in**, so you never run `docker login`:
   ```sh
   sudo apt install -y amazon-ecr-credential-helper
   ```
   Then add your registry to `~/.docker/config.json` in Ubuntu, keeping what is already there:
   ```json
   {
     "credsStore": "desktop.exe",
     "credHelpers": {
       "<account>.dkr.ecr.<region>.amazonaws.com": "ecr-login"
     }
   }
   ```
5. **Build and push**, from the checkout:
   ```sh
   cd /mnt/c/Users/<you>/Desktop/<checkout>
   export ECR_REGISTRY=<account>.dkr.ecr.<region>.amazonaws.com
   bash dev/build/build.sh ecr
   ```
   It checks your AWS sign-in, builds the frontend, blocks and image, and pushes two tags:
   `<commit>-<yyyymmddhhmm>` and `latest`. The last lines print both. What is pushed is what is on
   disk, uncommitted changes included.
6. **Deploy** by giving the EC2 instance the dated tag; see [On the EC2 instance](#on-the-ec2-instance).

Each later push is just step 5, after `aws sso login` if your session has expired. Add `--skip-ui`
when only `backend/` changed since the last build. For a Graviton (ARM) instance, set
`PLATFORM=linux/arm64`; see [Mode 2](#mode-2-push-to-amazon-ecr).

## Files

| File | What it is |
| ---- | ---------- |
| `dev/build/Dockerfile` | The production image. Copies the built frontend and blocks; does not build them |
| `dev/build/config.yml` | The image's config, filled from environment variables (`DB_HOST`, `DB_PASS`, …) |
| `dev/build/build.sh` | Builds the frontend, blocks and image, then runs it locally or pushes it |
| `dev/build/local/docker-compose.yml` | The local test stack: wiki, PostgreSQL 17, Mailpit |
| `dev/build/local/seed/settings/` | Settings applied to the local wiki through its API, on every `local` run |
| `dev/build/local/seed/db/` | Database snapshots restored when the local database is first created. Not in git |
| `.dockerignore` | Keeps `node_modules`, `.git` and local data out of the image's build context |

## How it works

The checkout stays where it is, on the Windows drive (for example
`/mnt/c/Users/<you>/Desktop/wiki` from WSL), so you edit it from Windows as usual and build what is on
disk without committing or copying anything.

The frontend and blocks are built in throwaway `node:26` containers rather than by Node in WSL. The
checkout's `node_modules` folders are a Windows install, with Windows builds of esbuild, rollup and
oxlint, so they can't run under Linux. Each build container keeps its Linux packages in a Docker
volume (`wiki-build-frontend-modules`, `wiki-build-blocks-modules`), and your Windows
`node_modules` are left untouched. You do not need Node in WSL at all.

## Requirements

| What | Needed for | Notes |
| ---- | ---------- | ----- |
| WSL 2 with Ubuntu (or another distro) | everything | `bash`, `sed`, `date` and `seq` come with it |
| Docker Desktop, WSL 2 engine | everything | Brings `docker`, `docker compose` and `docker buildx`. No separate install |
| `curl` | `local` | Waits for the wiki to start. Usually present; otherwise `sudo apt install -y curl` |
| `git` | `ecr` (optional) | Puts the commit into the image tag; without it the tag starts with `build` |
| AWS CLI v2 | `ecr` | Signing in to AWS (`aws sso login` / `aws configure`) |
| `amazon-ecr-credential-helper` | `ecr` | Lets Docker push to ECR with your AWS sign-in |
| `pg_dump` (PostgreSQL 17+ client) | taking database snapshots | Only to *make* a snapshot. Can run from the `postgres:17` image instead, see below |

**Nothing else is installed by hand.** Node, npm and the project's packages run inside containers, and
the images (`node:26`, `postgres:17`, `axllent/mailpit`) are downloaded by Docker on first use.

## One-time setup

### Windows

1. **WSL 2.** In PowerShell: `wsl --update`, then `wsl -l -v`. Your distro must show `VERSION 2`.
2. **Memory for the frontend build.** Docker Desktop's WSL 2 engine takes its memory from WSL, not
   from Docker's own settings. Create `C:\Users\<you>\.wslconfig`:
   ```ini
   [wsl2]
   memory=10GB
   swap=8GB
   ```
   Then `wsl --shutdown` and start Docker Desktop again.
3. **Docker Desktop:**
   - **Settings → General:** *Use the WSL 2 based engine* on.
   - **Settings → Resources → WSL Integration:** on for your distro.
   - **Don't also install Docker Engine inside the distro.** Two Docker installs fight over the
     `docker` command and the socket.

   From WSL, `docker version` should show both a Client and a Server.

### WSL (only needed for `ecr`)

The AWS account side (the repository, a builder's push rights and the instance's pull rights) is in
[`AWS-IAM.md`](./AWS-IAM.md). Someone with administrator rights in the account sets that up once.

1. **AWS CLI v2:**
   ```sh
   sudo apt update && sudo apt install -y unzip
   curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o awscliv2.zip
   unzip -q awscliv2.zip && sudo ./aws/install && rm -rf aws awscliv2.zip
   ```
2. **Sign in.** Either `aws configure sso` (then `aws sso login` whenever it expires) or
   `aws configure` with an IAM user's access keys. The identity needs push rights to the repository:
   the `AmazonEC2ContainerRegistryPowerUser` managed policy, or a policy scoped to one repository.
   Check with `aws sts get-caller-identity`.
3. **The ECR credential helper.** This lets Docker authenticate to ECR from your AWS CLI sign-in, so
   you never run `docker login`. It also avoids Docker Desktop's Windows credential store, which
   can't hold an ECR token (`error storing credentials … The stub received bad data`).
   ```sh
   sudo apt install -y amazon-ecr-credential-helper
   ```
   Then add a `credHelpers` entry to `~/.docker/config.json` **in WSL**:
   ```json
   {
     "credsStore": "desktop.exe",
     "credHelpers": {
       "<account>.dkr.ecr.<region>.amazonaws.com": "ecr-login"
     }
   }
   ```
   If you use a named SSO profile, `export AWS_PROFILE=<profile>` before pushing.
4. **The repository**, once, in the same region as the EC2 instance:
   `aws ecr create-repository --repository-name wiki --region <region>`.

## Mode 1: local test image

```sh
bash dev/build/build.sh local
```

This runs five steps:

1. Builds the frontend into `assets/` and the blocks into `blocks/compiled/`, in containers.
2. Builds the image as `wiki:local`.
3. Starts the stack in `dev/build/local/` under the Compose project `wiki-local`.
4. Waits until the wiki answers on `/_ready`. The first start runs every migration, which takes a
   minute or so.
5. Applies the settings preload (below), restarting the wiki if a setting needs it.

Then open:

- **Wiki:** http://localhost:8080. On a fresh database, sign in as `admin@example.com` /
  `localadmin`. The local stack sets that password through `ADMIN_PASS`, so there is no forced
  password change.
- **Mail inbox:** http://localhost:8026. To send mail there, set **Admin → Mail** to host
  `mailpit`, port `1025`, TLS off, no credentials.

The stack is separate from the dev container's. It has its own database, volumes and network, and
uses port 8080, not 3000, so it can run beside `npm run dev`.

| Command | What it does |
| ------- | ------------ |
| `bash dev/build/build.sh local` | Rebuild everything and restart the stack on the new image. Data is kept |
| `bash dev/build/build.sh local --skip-ui` | The same, reusing `assets/` and `blocks/compiled/` as they are. Use this when only `backend/` changed |
| `bash dev/build/build.sh local --no-seed` | Don't apply the settings preload this time |
| `bash dev/build/build.sh seed` | Apply the settings preload again to the running stack |
| `bash dev/build/build.sh logs` | Follow the wiki's log |
| `bash dev/build/build.sh down` | Stop the stack, keeping its data |
| `bash dev/build/build.sh reset` | Stop the stack and **delete its data**. The next `local` starts from an empty database and restores any snapshot again |

## Preloading configuration for testing

There are two ways to preload, and you can use them together.

**Settings files** are applied to the running wiki through its API on every `local` run, and
`seed` re-applies them on their own. They hold configuration only, and you keep them in git.

**Database snapshots** are restored once, when the local database is first created. They hold
everything (pages, users, settings), and are kept out of git.

### Settings files: `dev/build/local/seed/settings/*.json`

Each file is a list of API calls, applied in file-name order. Name them `10-…`, `20-…` to control
the order. A call is exactly what the admin area sends when you save a screen:

```json
{
  "description": "What this file sets up",
  "steps": [
    {
      "name": "Navigation: one site-wide menu",
      "method": "PUT",
      "path": "/sites/{siteId}",
      "body": { "navigation": { "createFolderMenus": false } }
    },
    {
      "name": "Security: 50 MB uploads",
      "method": "PUT",
      "path": "/system/security",
      "body": { "uploadMaxFileSize": 52428800 },
      "restart": true
    }
  ]
}
```

- **`path`** is relative to `/_api`. These placeholders are replaced in a path and anywhere in a
  body:
  - `{siteId}` is the local site.
  - `{localAuthId}` is the built-in local login strategy.
- **`body`** is merged onto what's stored, for the site and theme routes. Send only the keys you
  want to change.
- **`"restart": true`** marks a setting the server only reads when it starts, such as the upload
  size or CORS. The script restarts the wiki after applying it.
- **Finding the right call:** every endpoint is documented in Swagger at
  http://localhost:8080/_api. Or save the setting in the admin area with the browser's developer
  tools open (**Network** tab) and copy the request's method, path and body.

`10-site-defaults.json` is the working example. It sets:

- one site-wide sidebar: no per-folder menus, no "In this folder", no "Go up";
- the heading colours as a CSS override;
- a 50 MB upload limit.

More examples of what a file can set:

| Setting | Step |
| ------- | ---- |
| Site title | `PUT /sites/{siteId}` with `{ "title": "Test Wiki" }` |
| Theme CSS | `PUT /sites/{siteId}/theme` with `{ "injectCSS": "…" }` |
| Allowed email regex on the local login | `PUT /authentication/strategies/{localAuthId}` with `{ "allowedEmailRegex": "^[^@]+@(?:example\\.com)$" }` |
| Allowed email domains on the local login | `PUT /authentication/strategies/{localAuthId}` with `{ "allowedEmailDomains": ["example.com"] }` |
| Upload size | `PUT /system/security` with `{ "uploadMaxFileSize": 52428800 }` and `"restart": true` |

The preload signs in as `WIKI_ADMIN_EMAIL` / `WIKI_ADMIN_PASS`. It tries exactly once, because the
login endpoint is rate limited and every attempt counts. If it fails, fix the credentials before
retrying (see Troubleshooting).

Don't put secrets in settings files (webhook headers, SMTP or storage credentials). They are
committed.

### Database snapshots: `dev/build/local/seed/db/`

To test against real content, or against an instance already configured by hand, snapshot its
database and drop the file here:

```sh
pg_dump -Fc -h <host> -U <user> -d <wiki_db> -f dev/build/local/seed/db/snapshot.dump
bash dev/build/build.sh reset     # the snapshot is only restored into an empty database
bash dev/build/build.sh local
```

With no `pg_dump` installed, run it from the PostgreSQL image instead. `--network host` lets it reach
a database on your machine as `localhost`:

```sh
docker run --rm -it --network host -v "$PWD/dev/build/local/seed/db":/out postgres:17 \
  pg_dump -Fc -h <host> -U <user> -d <wiki_db> -f /out/snapshot.dump
```

- `*.dump` files (from `pg_dump -Fc`) are restored by `00-restore-dumps.sh`. Plain `*.sql` and
  `*.sql.gz` files are run by the PostgreSQL image itself. Files run in name order, once, when the
  database volume is first created. Run `reset` to restore again.
- Owners and grants are dropped, so a snapshot taken with any role restores as the local `wiki`
  role.
- The wiki migrates the restored database forward when it starts. A snapshot from an older commit
  is therefore fine; one from a **newer** commit than the image is not.
- Everything in this folder except the restore script is git-ignored: snapshots hold real accounts
  and content. It is also left out of the image's build context.

**Signing in after a restore:** `ADMIN_EMAIL` / `ADMIN_PASS` only apply to an empty database. With a
snapshot, the accounts are the snapshot's, so set the preload's credentials to an administrator in
it before running `local`:

```sh
export WIKI_ADMIN_EMAIL=you@example.com WIKI_ADMIN_PASS='…'
```

If that administrator has 2FA on, the preload can't sign in. Run with `--no-seed` and apply settings
in the browser instead.

**The site's hostname:** if the snapshot's site is bound to a real hostname (`wiki.example.com`)
rather than `*`, http://localhost:8080 won't find it. Rebind it with the management CLI inside the
container:

```sh
docker compose -p wiki-local exec wiki node --no-experimental-webstorage backend/cli.ts set-hostname --help
```

## Mode 2: push to Amazon ECR

```sh
export ECR_REGISTRY=<account>.dkr.ecr.<region>.amazonaws.com
bash dev/build/build.sh ecr
```

This checks your AWS sign-in, builds the frontend and blocks, then builds and pushes the image in one
step with two tags:

- `<commit>-<yyyymmddhhmm>`: unique per build, even when the working tree has uncommitted changes.
  Deploy and roll back by this tag.
- `latest`

`--skip-ui` works here as well.

The image is built for `linux/amd64`, which matches an x86 EC2 instance (t3, m5, m6i and similar).
For a Graviton instance (t4g, m7g and similar), set `PLATFORM=linux/arm64` and turn on Docker
Desktop's **Use containerd for pulling and storing images**. That build runs under emulation and is
much slower.

### On the EC2 instance

1. **Install** Docker and the Compose plugin (Amazon Linux 2023: `sudo dnf install -y docker`), and
   `amazon-ecr-credential-helper`. Set `~/.docker/config.json` to
   `{ "credsStore": "ecr-login" }`, so pulls never need a `docker login`.
2. **Attach an IAM role** with `AmazonEC2ContainerRegistryReadOnly` to the instance. Don't put
   access keys on the server.
3. **Run** the image with a compose file like `dev/build/local/docker-compose.yml`, with these
   changes:
   - `image:` set to `<registry>/wiki:<tag>`;
   - `DB_*` pointed at RDS for PostgreSQL 17, with `DB_SSL: 'true'`;
   - no `db` or `mailpit` service;
   - no `ADMIN_PASS`;
   - the port bound to `127.0.0.1` behind a reverse proxy that terminates HTTPS.
4. **Upgrade** by changing the tag, then `docker compose pull && docker compose up -d`. Migrations run
   on start. Snapshot the database first.
5. **Behind the proxy:**
   - raise its body-size limit to at least the wiki's upload limit (nginx: `client_max_body_size`);
   - turn on **Admin → Security → Trust Proxy**.

## Variables

| Variable | Default | Used by |
| -------- | ------- | ------- |
| `ECR_REGISTRY` | (required) | `ecr`: `<account>.dkr.ecr.<region>.amazonaws.com` |
| `ECR_REPOSITORY` | `wiki` | `ecr` |
| `TAG` | `<commit>-<timestamp>` | `ecr`: the image tag pushed beside `latest` |
| `PLATFORM` | `linux/amd64` | both |
| `WIKI_LOCAL_IMAGE` | `wiki:local` | `local` |
| `WIKI_LOCAL_PORT` | `8080` | `local`: the wiki on the host |
| `WIKI_LOCAL_MAIL_PORT` | `8026` | `local`: the Mailpit inbox on the host |
| `WIKI_ADMIN_EMAIL` / `WIKI_ADMIN_PASS` | `admin@example.com` / `localadmin` | `local`: the administrator created on an empty database, and who the preload signs in as |
| `NODE_IMAGE` | `node:26` | the frontend and blocks builds |

## Troubleshooting

**`error getting credentials` when pulling `node:26` or `postgres:17`.** Docker in WSL is set to keep
credentials in Docker Desktop's Windows store (`"credsStore": "desktop.exe"` in
`~/.docker/config.json`), and the helper behind it isn't answering. Check that Docker Desktop is
running and WSL Integration is on for this distro. If it still fails, remove the `credsStore` line
from the WSL `~/.docker/config.json` and keep only `credHelpers`. Public images need no credentials,
and ECR uses its own helper.

**The frontend build is killed, or ends with `JavaScript heap out of memory`.** WSL doesn't have
enough memory. Raise `memory` in `.wslconfig` (see One-time setup), then run `wsl --shutdown`.

**`port is already allocated`.** Something else uses 8080 or 8026. Pick other ports with
`WIKI_LOCAL_PORT=8090 WIKI_LOCAL_MAIL_PORT=8027 bash dev/build/build.sh local`.

**The preload can't sign in.** The credentials don't match an administrator in the database. Usually
the database was created earlier with other credentials, or restored from a snapshot. Set
`WIKI_ADMIN_EMAIL` / `WIKI_ADMIN_PASS` to match, or run `reset` to start from an empty database.

After several failed attempts, the login is rate limited for 15 minutes. To clear it:

```sh
docker compose -p wiki-local exec db psql -U wiki -d wiki -c 'DELETE FROM wiki."rateLimits"'
```

**A snapshot wasn't restored.** It's only restored into an empty database. Run `reset`, then `local`.
`docker compose -p wiki-local logs db` shows what the restore did.

**`exec format error` on EC2.** The image was built for the wrong architecture. Run `uname -m` on
the instance (`x86_64` → `linux/amd64`, `aarch64` → `linux/arm64`) and rebuild with that
`PLATFORM`.
