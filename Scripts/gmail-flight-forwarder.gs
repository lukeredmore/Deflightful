/**
 * Gmail Apps Script: forwards flight confirmation emails and .pkpass boarding passes
 * to your Soma Flight `email-inbound` Edge Function.
 *
 * Runs inside your own Google account (no Gmail OAuth is shared with Soma Flight).
 * Required Script Properties (Project Settings -> Script Properties):
 *   - EMAIL_INBOUND_URL    e.g. https://<project-ref>.supabase.co/functions/v1/email-inbound
 *   - EMAIL_INBOUND_SECRET matching the Edge Function's EMAIL_INBOUND_SECRET
 * Optional Script Properties:
 *   - EMAIL_INBOUND_QUERY  custom Gmail search (defaults to confirmations & .pkpass)
 */

var DONE_LABEL = "Flights/Imported";
var DEFAULT_QUERY =
  '(has:attachment filename:pkpass) OR subject:("flight confirmation" OR "boarding pass" OR "e-ticket" OR "itinerary")';

function forwardFlightEmails() {
  var props = PropertiesService.getScriptProperties();
  var url = props.getProperty("EMAIL_INBOUND_URL");
  var secret = props.getProperty("EMAIL_INBOUND_SECRET");
  if (!url || !secret) {
    throw new Error("Set EMAIL_INBOUND_URL and EMAIL_INBOUND_SECRET in Script Properties.");
  }

  var baseQuery = props.getProperty("EMAIL_INBOUND_QUERY") || DEFAULT_QUERY;
  var query = "(" + baseQuery + ') -label:"' + DONE_LABEL + '"';
  var threads = GmailApp.search(query, 0, 20);
  if (threads.length === 0) return;

  var doneLabel = GmailApp.getUserLabelByName(DONE_LABEL) || GmailApp.createLabel(DONE_LABEL);

  for (var i = 0; i < threads.length; i++) {
    var thread = threads[i];
    var messages = thread.getMessages();
    var allOk = true;

    for (var j = 0; j < messages.length; j++) {
      var msg = messages[j];
      var attachments = [];
      var rawAtts = msg.getAttachments({ includeInlineImages: false, includeAttachments: true });
      for (var k = 0; k < rawAtts.length; k++) {
        var att = rawAtts[k];
        var name = (att.getName() || "").toLowerCase();
        var ct = (att.getContentType() || "").toLowerCase();
        if (name.slice(-7) === ".pkpass" || ct.indexOf("vnd.apple.pkpass") !== -1) {
          attachments.push({
            filename: att.getName(),
            contentType: att.getContentType(),
            contentBase64: Utilities.base64Encode(att.getBytes()),
          });
        }
      }

      var payload = {
        subject: msg.getSubject(),
        html: msg.getBody(),
        text: msg.getPlainBody(),
        attachments: attachments,
        sentAt: msg.getDate().toISOString(),
      };

      var res = UrlFetchApp.fetch(url, {
        method: "post",
        contentType: "application/json",
        headers: { Authorization: "Bearer " + secret },
        payload: JSON.stringify(payload),
        muteHttpExceptions: true,
      });

      var code = res.getResponseCode();
      if (code < 200 || code >= 300) {
        allOk = false;
        Logger.log("email-inbound failed (" + code + "): " + res.getContentText());
        break;
      }
    }

    if (allOk) {
      thread.addLabel(doneLabel);
    }
  }
}
