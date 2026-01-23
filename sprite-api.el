;;; sprite-api.el --- HTTP API client for Sprites -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Thomas Ptacek

;; Author: Thomas Ptacek <thomas@sockpuppet.org>
;; Keywords: internal

;; This file is part of sprite-tramp.

;;; Commentary:

;; Low-level HTTP API client for sprites.dev REST API.
;; Uses url.el for HTTP requests.

;;; Code:

(require 'url)
(require 'json)

(defconst sprite-api-base-url "https://api.sprites.dev/v1"
  "Base URL for the Sprites API.")

(defvar sprite-api--token-cache (make-hash-table :test 'equal)
  "Cache of API tokens keyed by org name.")

(defvar sprite-api--orgs-cache nil
  "Cached list of orgs.  Set once per session.")

(defun sprite-api-get-orgs ()
  "Get list of configured orgs from the sprite CLI.
Returns a list of org name strings.  Cached after first call."
  (or sprite-api--orgs-cache
      (setq sprite-api--orgs-cache
            (with-temp-buffer
              (let ((exit-code (call-process "sprite" nil t nil "org" "list")))
                (if (zerop exit-code)
                    (let ((output (buffer-string))
                          (orgs '()))
                      (dolist (line (split-string output "\n"))
                        (when (string-match "^[[:space:]]*[0-9]+\\.[[:space:]]+\\([^[:space:]]+\\)" line)
                          (push (match-string 1 line) orgs)))
                      (nreverse orgs))
                  (error "Failed to run sprite org list: %s" (buffer-string))))))))

(defun sprite-api-get-token (org)
  "Get API token for ORG.
Caches the token for the session.  Retrieves it using `sprite api -o ORG / -v'."
  (or (gethash org sprite-api--token-cache)
      (let ((token (sprite-api--fetch-token org)))
        (when token
          (puthash org token sprite-api--token-cache))
        token)))

(defun sprite-api--fetch-token (org)
  "Fetch API token for ORG by parsing verbose curl output."
  (with-temp-buffer
    (let ((exit-code (call-process "sprite" nil t nil
                                   "api" "-o" org "/" "-v")))
      (if (zerop exit-code)
          (let ((output (buffer-string)))
            ;; Look for "> authorization: Bearer ..."
            (when (string-match "> authorization: Bearer \\([^\r\n]+\\)" output)
              (match-string 1 output)))
        (message "Failed to get token for org %s" org)
        nil))))

(defun sprite-api--request (method url token &optional body)
  "Make an HTTP request to the Sprites API.
METHOD is the HTTP method (GET, POST, etc.).
URL is the full URL.
TOKEN is the Bearer token.
BODY is optional request body.
Returns parsed JSON response or nil on error."
  (let ((url-request-method method)
        (url-request-extra-headers
         `(("Authorization" . ,(concat "Bearer " token))
           ("Content-Type" . "application/json")
           ("Accept" . "application/json")))
        (url-request-data (when body (encode-coding-string body 'utf-8))))
    (with-current-buffer (url-retrieve-synchronously url t)
      (goto-char (point-min))
      ;; Skip HTTP headers
      (re-search-forward "^\r?\n" nil t)
      (let ((json-object-type 'alist)
            (json-array-type 'list)
            (json-key-type 'symbol))
        (condition-case err
            (json-read)
          (error
           (message "JSON parse error: %s" err)
           nil))))))

(defun sprite-api-list-sprites (_org token)
  "List all sprites for org using TOKEN.
Returns a list of sprite alists.  ORG argument reserved for future use."
  (let* ((url (concat sprite-api-base-url "/sprites"))
         (response (sprite-api--request "GET" url token)))
    (when response
      (alist-get 'sprites response))))

;;; ============================================================
;;; Filesystem API
;;; ============================================================

(defun sprite-api-fs-list (sprite token path)
  "List files at PATH on SPRITE using TOKEN.
Returns an alist with keys: path, entries, count.
Each entry has: name, path, type, size, mode, modTime, isDir."
  (let* ((url (format "%s/sprites/%s/fs/list?path=%s"
                      sprite-api-base-url
                      (url-hexify-string sprite)
                      (url-hexify-string path)))
         (response (sprite-api--request "GET" url token)))
    response))

(defun sprite-api-fs-read (sprite token path)
  "Read file contents at PATH on SPRITE using TOKEN.
Returns the raw file contents as a string.
Signals `file-missing' if file does not exist."
  (let* ((url (format "%s/sprites/%s/fs/read?path=%s"
                      sprite-api-base-url
                      (url-hexify-string sprite)
                      (url-hexify-string path)))
         (url-request-method "GET")
         (url-request-extra-headers
          `(("Authorization" . ,(concat "Bearer " token)))))
    (with-current-buffer (url-retrieve-synchronously url t)
      (goto-char (point-min))
      ;; Check HTTP status
      (let ((status-code nil))
        (when (looking-at "HTTP/[0-9.]+ \\([0-9]+\\)")
          (setq status-code (string-to-number (match-string 1))))
        ;; Skip HTTP headers
        (re-search-forward "^\r?\n" nil t)
        (let ((body (buffer-substring-no-properties (point) (point-max))))
          (when (and status-code (>= status-code 400))
            ;; Try to parse error JSON
            (condition-case nil
                (let* ((json-object-type 'alist)
                       (json-key-type 'symbol)
                       (err-response (json-read-from-string body)))
                  (sprite-api--check-response-error err-response url))
              (error
               (signal 'file-error (list "Reading file" status-code path)))))
          body)))))

(defun sprite-api--parse-mode (mode-string)
  "Convert octal MODE-STRING like \"644\" to an integer."
  (string-to-number mode-string 8))

(defun sprite-api--parse-time (iso-time)
  "Convert ISO-TIME string to Emacs time value.
Handles formats like:
  - 2026-01-21T00:14:25Z (ISO 8601)
  - 2026-01-21 00:14:25.61640854 +0000 (Go time format)"
  (condition-case nil
      (if (and iso-time (stringp iso-time) (not (string-empty-p iso-time)))
          (let* (;; Remove nanoseconds (.123456789) if present
                 (cleaned (replace-regexp-in-string "\\.[0-9]+" "" iso-time))
                 ;; Normalize T separator to space
                 (cleaned (replace-regexp-in-string "T" " " cleaned))
                 ;; Normalize Z to +0000
                 (cleaned (replace-regexp-in-string "Z\\'" " +0000" cleaned))
                 ;; Parse using date-to-time which is more robust
                 (parsed (date-to-time cleaned)))
            (or parsed (current-time)))
        (current-time))
    (error (current-time))))

;;; ============================================================
;;; Error Handling
;;; ============================================================

(defun sprite-api--check-response-error (response url)
  "Check RESPONSE for API error and signal appropriate Emacs error.
URL is used for error messages."
  (when (and response (alist-get 'error response))
    (let ((err-msg (alist-get 'error response))
          (err-code (alist-get 'code response))
          (err-path (alist-get 'path response)))
      (cond
       ((or (string-match-p "not found" (downcase (or err-msg "")))
            (string-equal err-code "ENOENT"))
        (signal 'file-missing (list "Opening file" "No such file or directory" err-path)))
       ((or (string-match-p "permission" (downcase (or err-msg "")))
            (string-equal err-code "EACCES"))
        (signal 'file-error (list "Opening file" "Permission denied" err-path)))
       ((string-match-p "not a directory" (downcase (or err-msg "")))
        (signal 'file-error (list "Not a directory" err-path)))
       ((string-match-p "directory not empty" (downcase (or err-msg "")))
        (signal 'file-error (list "Directory not empty" err-path)))
       ((string-match-p "already exists" (downcase (or err-msg "")))
        (signal 'file-already-exists (list "File exists" err-path)))
       (t
        (signal 'file-error (list "Sprite API error" err-msg err-path)))))))

(defun sprite-api--request-raw (method url token &optional body content-type)
  "Make an HTTP request returning raw response body.
METHOD is the HTTP method.
URL is the full URL.
TOKEN is the Bearer token.
BODY is optional request body (raw bytes).
CONTENT-TYPE defaults to application/octet-stream for raw data."
  (let ((url-request-method method)
        (url-request-extra-headers
         `(("Authorization" . ,(concat "Bearer " token))
           ("Content-Type" . ,(or content-type "application/octet-stream"))))
        (url-request-data body))
    (with-current-buffer (url-retrieve-synchronously url t)
      (goto-char (point-min))
      ;; Get HTTP status code
      (let ((status-code nil))
        (when (looking-at "HTTP/[0-9.]+ \\([0-9]+\\)")
          (setq status-code (string-to-number (match-string 1))))
        ;; Skip HTTP headers
        (re-search-forward "^\r?\n" nil t)
        ;; Check for error responses
        (let ((body-start (point))
              (body-content (buffer-substring-no-properties (point) (point-max))))
          (when (and status-code (>= status-code 400))
            ;; Try to parse as JSON error
            (condition-case nil
                (let* ((json-object-type 'alist)
                       (json-array-type 'list)
                       (json-key-type 'symbol)
                       (err-response (json-read-from-string body-content)))
                  (sprite-api--check-response-error err-response url))
              (error
               (signal 'file-error (list "Sprite API HTTP error" status-code body-content)))))
          body-content)))))

;;; ============================================================
;;; Write Operations
;;; ============================================================

(defun sprite-api-fs-write (sprite token path content &optional mode mkdir)
  "Write CONTENT to PATH on SPRITE using TOKEN.
MODE is optional octal mode string like \"644\".
MKDIR if non-nil creates parent directories.
Returns response alist with path, size, mode."
  (let* ((mode-param (if mode (format "&mode=%s" mode) ""))
         (mkdir-param (if mkdir "&mkdir=true" ""))
         (url (format "%s/sprites/%s/fs/write?path=%s%s%s"
                      sprite-api-base-url
                      (url-hexify-string sprite)
                      (url-hexify-string path)
                      mode-param
                      mkdir-param))
         (response-body (sprite-api--request-raw "PUT" url token content)))
    ;; Parse JSON response
    (condition-case nil
        (let* ((json-object-type 'alist)
               (json-array-type 'list)
               (json-key-type 'symbol))
          (json-read-from-string response-body))
      (error nil))))

(defun sprite-api-fs-delete (sprite token path &optional recursive)
  "Delete PATH on SPRITE using TOKEN.
RECURSIVE if non-nil deletes directories recursively.
Returns response alist with deleted paths and count."
  (let* ((url (format "%s/sprites/%s/fs/delete"
                      sprite-api-base-url
                      (url-hexify-string sprite)))
         (body (json-encode `((path . ,path)
                              (workingDir . "/")
                              (recursive . ,(if recursive t :json-false))
                              (asRoot . :json-false))))
         (url-request-method "DELETE")
         (url-request-extra-headers
          `(("Authorization" . ,(concat "Bearer " token))
            ("Content-Type" . "application/json")))
         (url-request-data (encode-coding-string body 'utf-8)))
    (with-current-buffer (url-retrieve-synchronously url t)
      (goto-char (point-min))
      (let ((status-code nil))
        (when (looking-at "HTTP/[0-9.]+ \\([0-9]+\\)")
          (setq status-code (string-to-number (match-string 1))))
        (re-search-forward "^\r?\n" nil t)
        (let* ((json-object-type 'alist)
               (json-array-type 'list)
               (json-key-type 'symbol)
               (response (condition-case nil (json-read) (error nil))))
          (when (and status-code (>= status-code 400))
            (sprite-api--check-response-error response url))
          response)))))

(defun sprite-api-fs-rename (sprite token source dest)
  "Rename SOURCE to DEST on SPRITE using TOKEN."
  (let* ((url (format "%s/sprites/%s/fs/rename"
                      sprite-api-base-url
                      (url-hexify-string sprite)))
         (body (json-encode `((source . ,source)
                              (dest . ,dest)
                              (workingDir . "/")
                              (asRoot . :json-false)))))
    (sprite-api--request "POST" url token body)))

(defun sprite-api-fs-copy (sprite token source dest &optional recursive preserve-attrs)
  "Copy SOURCE to DEST on SPRITE using TOKEN.
RECURSIVE if non-nil copies directories recursively.
PRESERVE-ATTRS if non-nil preserves file attributes."
  (let* ((url (format "%s/sprites/%s/fs/copy"
                      sprite-api-base-url
                      (url-hexify-string sprite)))
         (body (json-encode `((source . ,source)
                              (dest . ,dest)
                              (workingDir . "/")
                              (recursive . ,(if recursive t :json-false))
                              (preserveAttrs . ,(if preserve-attrs t :json-false))
                              (asRoot . :json-false)))))
    (sprite-api--request "POST" url token body)))

(defun sprite-api-fs-chmod (sprite token path mode &optional recursive)
  "Change mode of PATH to MODE on SPRITE using TOKEN.
MODE is an octal string like \"755\".
RECURSIVE if non-nil applies to all files in directory."
  (let* ((url (format "%s/sprites/%s/fs/chmod"
                      sprite-api-base-url
                      (url-hexify-string sprite)))
         (body (json-encode `((path . ,path)
                              (workingDir . "/")
                              (mode . ,mode)
                              (recursive . ,(if recursive t :json-false))
                              (asRoot . :json-false)))))
    (sprite-api--request "POST" url token body)))

;;; ============================================================
;;; Exec API (for mkdir and other commands)
;;; ============================================================

(defun sprite-api-exec (sprite token cmd &optional stdin dir)
  "Execute CMD on SPRITE using TOKEN.
CMD is a list of command and arguments.
STDIN is optional string to send as stdin.
DIR is optional working directory.
Returns stdout as a string (stripped of exec API framing bytes)."
  (let* ((cmd-params (mapconcat (lambda (c) (format "cmd=%s" (url-hexify-string c)))
                                cmd "&"))
         (dir-param (if dir (format "&dir=%s" (url-hexify-string dir)) ""))
         (url (format "%s/sprites/%s/exec?%s%s"
                      sprite-api-base-url
                      (url-hexify-string sprite)
                      cmd-params
                      dir-param))
         (url-request-method "POST")
         (url-request-extra-headers
          `(("Authorization" . ,(concat "Bearer " token))
            ("Content-Type" . "application/octet-stream")))
         (url-request-data (when stdin (encode-coding-string stdin 'utf-8))))
    (with-current-buffer (url-retrieve-synchronously url t)
      (goto-char (point-min))
      (let ((status-code nil))
        (when (looking-at "HTTP/[0-9.]+ \\([0-9]+\\)")
          (setq status-code (string-to-number (match-string 1))))
        (re-search-forward "^\r?\n" nil t)
        (let ((body (buffer-substring-no-properties (point) (point-max))))
          (when (and status-code (>= status-code 400))
            (signal 'file-error (list "Sprite exec error" status-code body)))
          ;; Strip exec API framing: SOH (0x01) prefix, and trailing control chars
          (sprite-api--strip-exec-framing body))))))

(defun sprite-api--strip-exec-framing (data)
  "Strip exec API framing bytes from DATA.
The exec API returns framed output: SOH (0x01) + stdout + control bytes."
  (let ((start 0)
        (end (length data)))
    ;; Skip leading SOH (0x01) byte if present
    (when (and (> end 0) (= (aref data 0) 1))
      (setq start 1))
    ;; Strip trailing control characters (0x00-0x1F except newline/tab)
    (while (and (> end start)
                (let ((c (aref data (1- end))))
                  (and (< c 32) (/= c 10) (/= c 9))))
      (setq end (1- end)))
    ;; Also strip trailing whitespace
    (setq data (substring data start end))
    (string-trim-right data)))

(provide 'sprite-api)
;;; sprite-api.el ends here
