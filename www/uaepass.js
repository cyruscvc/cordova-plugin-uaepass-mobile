var exec = require('cordova/exec');

var SERVICE = 'UaePassMobile';

/**
 * Start the UAE PASS mobileondevice flow inside a webview this plugin controls.
 *
 * config = {
 *   authUrl:        full stg-id.uaepass.ae/idshub/authorize?... URL (acr = mobileondevice)
 *   prodScheme:     'uaepass://'                 // what UAE PASS emits by default
 *   targetScheme:   'uaepassstg://'              // what you actually want launched
 *   redirectScheme: 'com.outsystemsenterprise.mictst.MIC://'   // your redirect_uri scheme
 *   resumePath:     'uaepass_resume'             // path used to bounce back into your app
 * }
 *
 * onResult(code)   -> called with the OIDC authorization code (final success)
 * onError(message) -> called on cancel / failure / timeout
 */
function start(config, onResult, onError) {
  exec(onResult, onError, SERVICE, 'start', [config]);
}

/**
 * Called AFTER your app is re-opened via the resume deep link
 * (com.outsystemsenterprise.mictst.MIC://MIC/uaepass_resume?url=<encoded mobileWaiting>).
 * Loads the mobileWaiting URL in a webview sharing the same cookie store so the
 * IdP session resumes and issues the code to your redirect_uri.
 *
 * mobileWaitingUrl -> the decoded value of the `url` param from the resume deep link
 */
function resume(mobileWaitingUrl, onResult, onError) {
  exec(onResult, onError, SERVICE, 'resume', [mobileWaitingUrl]);
}

module.exports = { start: start, resume: resume };
