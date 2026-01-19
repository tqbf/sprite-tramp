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

(defun sprite-api-get-orgs ()
  "Get list of configured orgs from the sprite CLI.
Returns a list of org name strings."
  (with-temp-buffer
    (let ((exit-code (call-process "sprite" nil t nil "org" "list")))
      (if (zerop exit-code)
          (let ((output (buffer-string))
                (orgs '()))
            ;; Parse lines like "  1. thomas-ptacek (via fly.io login: ...)"
            (dolist (line (split-string output "\n"))
              (when (string-match "^[[:space:]]*[0-9]+\\.[[:space:]]+\\([^[:space:]]+\\)" line)
                (push (match-string 1 line) orgs)))
            (nreverse orgs))
        (error "Failed to run sprite org list: %s" (buffer-string))))))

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

(defun sprite-api-list-sprites (org token)
  "List all sprites for ORG using TOKEN.
Returns a list of sprite alists."
  (let* ((url (concat sprite-api-base-url "/sprites"))
         (response (sprite-api--request "GET" url token)))
    (when response
      (alist-get 'sprites response))))

(provide 'sprite-api)
;;; sprite-api.el ends here
