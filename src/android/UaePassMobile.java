package ae.mubadala.uaepass;

import android.app.Dialog;
import android.content.Intent;
import android.net.Uri;
import android.view.ViewGroup;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.webkit.WebResourceRequest;

import org.apache.cordova.CallbackContext;
import org.apache.cordova.CordovaPlugin;
import org.json.JSONObject;

import java.net.URLEncoder;

public class UaePassMobile extends CordovaPlugin {

    private CallbackContext callback;
    private String prodScheme, targetScheme, redirectScheme, resumePath;
    private Dialog dialog;

    @Override
    public boolean execute(String action, org.json.JSONArray args, CallbackContext cb) throws org.json.JSONException {
        if ("start".equals(action)) {
            JSONObject cfg = args.getJSONObject(0);
            callback       = cb;
            prodScheme     = cfg.optString("prodScheme", "uaepass://");
            targetScheme   = cfg.optString("targetScheme", "uaepassstg://");
            redirectScheme = cfg.optString("redirectScheme", "");
            resumePath     = cfg.optString("resumePath", "uaepass_resume");
            final String authUrl = cfg.getString("authUrl");
            cordova.getActivity().runOnUiThread(() -> present(authUrl));
            return true;
        } else if ("resume".equals(action)) {
            if (cb != null) callback = cb;
            final String mw = args.getString(0);
            cordova.getActivity().runOnUiThread(() -> present(mw));
            return true;
        }
        return false;
    }

    private void present(String url) {
        WebView web = new WebView(cordova.getActivity());
        web.getSettings().setJavaScriptEnabled(true);
        web.getSettings().setDomStorageEnabled(true);
        web.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest req) {
                return handle(req.getUrl().toString());
            }
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, String url) { // pre-API24
                return handle(url);
            }
        });

        dialog = new Dialog(cordova.getActivity(), android.R.style.Theme_Black_NoTitleBar_Fullscreen);
        dialog.setContentView(web, new ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        dialog.setOnCancelListener(d -> finishError("cancelled"));
        dialog.show();
        web.loadUrl(url);
    }

    private boolean handle(String url) {
        android.util.Log.d("UaePass", "nav -> " + url); // watch logcat for the real payload

        // 1) outbound handoff to the UAE PASS app
        if (url.toLowerCase().startsWith(prodScheme.toLowerCase())) {
            String rewritten = rewriteHandoff(url);
            try {
                Intent i = new Intent(Intent.ACTION_VIEW, Uri.parse(rewritten));
                cordova.getActivity().startActivity(i);
            } catch (Exception e) {
                finishError("Could not open UAE PASS app (installed? in <queries>?)");
            }
            return true;
        }

        // 2) final redirect with the code
        if (redirectScheme != null && redirectScheme.length() > 0 && url.startsWith(redirectScheme)) {
            Uri u = Uri.parse(url);
            String code = u.getQueryParameter("code");
            String err  = u.getQueryParameter("error");
            if (code != null && code.length() > 0) finishCode(code);
            else finishError(err != null ? err : "No code in redirect");
            return true;
        }
        return false; // let http(s) hops load normally
    }

    // See the iOS comment: successurl/failureurl arrive UNENCODED; split on the
    // &failureurl= boundary rather than URL-parsing. Tune against logcat payload.
    private String rewriteHandoff(String url) {
        String out = targetScheme + url.substring(prodScheme.length());
        String lower = out.toLowerCase();
        int s = lower.indexOf("successurl=");
        int f = lower.indexOf("failureurl=");
        if (s < 0 || f < 0) return out;

        int sValStart = s + "successurl=".length();
        int ampBeforeF = lower.indexOf("&failureurl=", sValStart);
        int sValEnd = (ampBeforeF >= 0) ? ampBeforeF : f - 1;
        String successVal = out.substring(sValStart, sValEnd);
        String failureVal = out.substring(f + "failureurl=".length());

        String head = out.substring(0, s);
        return head + "successurl=" + wrap(successVal) + "&failureurl=" + wrap(failureVal);
    }

    private String wrap(String original) {
        String enc;
        try { enc = URLEncoder.encode(original, "UTF-8"); }
        catch (Exception e) { enc = original; }
        return redirectScheme + "MIC/" + resumePath + "?url=" + enc;
    }

    private void finishCode(String code) { callback.success(code); dismiss(); }
    private void finishError(String msg) { callback.error(msg); dismiss(); }

    private void dismiss() {
        cordova.getActivity().runOnUiThread(() -> {
            if (dialog != null && dialog.isShowing()) dialog.dismiss();
            dialog = null;
        });
    }
}
