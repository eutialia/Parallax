# The SMB server the ParallaxFileBrowse cases connect to: real Samba, so sign-in, share listing and
# error codes are a server's and not ours. Shares are bind-mounted from the test's own directory.
FROM alpine:3.22

RUN apk add --no-cache samba samba-common-tools samba-client coreutils

# viewer signs in everywhere but Locked. rotating is the account whose password a case changes.
RUN adduser -D -H -s /sbin/nologin viewer \
 && adduser -D -H -s /sbin/nologin rotating \
 && adduser -D -H -s /sbin/nologin keeper \
 && printf 'viewer-pass\nviewer-pass\n' | smbpasswd -a -s viewer \
 && printf 'rotating-pass\nrotating-pass\n' | smbpasswd -a -s rotating \
 && printf 'keeper-pass\nkeeper-pass\n' | smbpasswd -a -s keeper \
 && mkdir -p /shares/media /shares/backup /shares/locked /shares/vault

COPY smb.conf /etc/samba/smb.conf

EXPOSE 445
CMD ["smbd", "--foreground", "--no-process-group", "--debug-stdout"]
