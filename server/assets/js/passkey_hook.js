// Runs the browser half of the passkey ceremonies for a LiveView.
// The server pushes "passkey:create" or "passkey:get" with WebAuthn options whose
// binary fields are unpadded base64url; this hook answers with
// "passkey:created", "passkey:asserted" or "passkey:failed".

const fromB64url = (text) => {
  const padded = text.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(text.length / 4) * 4, "=")
  return Uint8Array.from(atob(padded), (ch) => ch.charCodeAt(0)).buffer
}

const toB64url = (buffer) => {
  let raw = ""
  for (const byte of new Uint8Array(buffer)) raw += String.fromCharCode(byte)
  return btoa(raw).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "")
}

const describeFailure = (err) => ({name: err?.name || "Error", message: err?.message || String(err)})

export const Passkey = {
  mounted() {
    this.handleEvent("passkey:create", async ({options}) => {
      if (!window.PublicKeyCredential) return this.pushEvent("passkey:failed", {name: "NotSupportedError", message: ""})
      try {
        const cred = await navigator.credentials.create({
          publicKey: {
            ...options,
            challenge: fromB64url(options.challenge),
            user: {...options.user, id: fromB64url(options.user.id)},
          },
        })
        this.pushEvent("passkey:created", {
          rawId: toB64url(cred.rawId),
          attestationObject: toB64url(cred.response.attestationObject),
          clientDataJSON: toB64url(cred.response.clientDataJSON),
        })
      } catch (err) {
        this.pushEvent("passkey:failed", describeFailure(err))
      }
    })

    this.handleEvent("passkey:get", async ({options}) => {
      if (!window.PublicKeyCredential) return this.pushEvent("passkey:failed", {name: "NotSupportedError", message: ""})
      try {
        const cred = await navigator.credentials.get({
          publicKey: {...options, challenge: fromB64url(options.challenge)},
        })
        this.pushEvent("passkey:asserted", {
          rawId: toB64url(cred.rawId),
          authenticatorData: toB64url(cred.response.authenticatorData),
          signature: toB64url(cred.response.signature),
          clientDataJSON: toB64url(cred.response.clientDataJSON),
          userHandle: cred.response.userHandle ? toB64url(cred.response.userHandle) : null,
        })
      } catch (err) {
        this.pushEvent("passkey:failed", describeFailure(err))
      }
    })
  },
}
