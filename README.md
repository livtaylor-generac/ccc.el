# ccc.el

Semantic code search for Emacs, powered by [cocoindex-code](https://github.com/cocoindex-io/cocoindex-code).

Results appear in the minibuffer via `vertico`/`consult` with live buffer preview, fringe range indicators, and `marginalia` annotations showing line range, language, and score.

## TODO
Update README

## Dependencies

- Emacs 28.1+
- [consult](https://github.com/minad/consult)
- [marginalia](https://github.com/minad/marginalia)
- [vertico](https://github.com/minad/vertico) (recommended, any completing-read UI works)
- The `cocoindex-code` Docker container running (`docker ps` should show `cocoindex-code`)
- `ccc-json` script in your PATH (see below)

## Setup

### 1. Start the container

```sh
docker compose up -d
```

### 2. Install the host-side search script

`ccc-json` is the Python script that talks to the container and returns JSON results. Copy it to somewhere in your PATH:

```sh
cp parse_ccc_results.py ~/bin/ccc-json
chmod +x ~/bin/ccc-json
pip install docker msgspec  # host-side dependencies
```

### 3. Activate the shell helper

Source `activate-ccc` to define the `ccc` shell function (checks the container is running first):

```sh
source /path/to/activate-ccc
```

Add this to your shell rc file to activate it automatically.

### 4. Load `ccc.el`

```elisp
(add-to-list 'load-path "/path/to/cocoindex-code")
(require 'ccc)
```

Or with `use-package`:

```elisp
(use-package ccc
  :load-path "/path/to/cocoindex-code"
  :commands (ccc-search))
```

## Usage

### Search

```
M-x ccc-search
```

Type a natural language query or code snippet. Results are ranked by semantic similarity score and displayed in the minibuffer. As you move through candidates:

- The file opens in a preview buffer
- A fringe bar marks the exact matched line range
- Marginalia shows line range, language, and score

Press `RET` to jump to the selected result.

### Index

Before searching a project for the first time, or after significant changes, sync the vector index:

```sh
ccc index
```

Run from within the project directory.

## Configuration

```elisp
;; Fix the project root instead of auto-detecting via project.el
(setq ccc-project-root "/path/to/my/project")

;; Change the search script name/path
(setq ccc-json-command "ccc-json")

;; Number of results to return per query
(setq ccc-search-results-limit 10)
```

## How it works

`ccc-search` calls `ccc-json` via `shell-command-to-string`, which runs a Python one-liner inside the container using `docker exec`. The container's cocoindex-code daemon handles embedding and vector search, returning results as JSON. `ccc.el` parses the response and feeds it to `consult--read` with a custom completion table, state function for live preview, and marginalia annotator.
