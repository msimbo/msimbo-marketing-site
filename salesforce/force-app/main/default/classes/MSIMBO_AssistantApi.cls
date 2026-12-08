/**
 * REST API for the MSIMBO Assistant in Slack (n8n-cloud Agent), called as the n8n integration user.
 * The onboarding checklist has its own API (RTS_OnboardingApi).
 *
 *   GET  /services/apexrest/msimbo/assistant/student?slackUserId=U123&email=a@b.com
 *        The student's program, cohort (channel, Moodle course, week number) and onboarding count.
 *        email is only needed the first time, to link the Slack user.
 *   GET  /services/apexrest/msimbo/assistant/attendance?slackUserId=U123
 *        The student's attendance totals, hours, last 10 sessions and absences already reported.
 *   POST /services/apexrest/msimbo/assistant/absence
 *        {"slackUserId": "U123", "date": "2026-11-05", "kind": "absent|late|leaving_early", "reason": "..."}
 *   GET  /services/apexrest/msimbo/assistant/cohorts
 *        Cohorts the assistant serves, with today's class (if any) and the next class day.
 *   GET  /services/apexrest/msimbo/assistant/staff
 *        Every current student's onboarding and attendance, for staff questions and summaries.
 *   GET  /services/apexrest/msimbo/assistant/period-report[?periodStart=2026-11-02]
 *        Attendance by day for a pay period (default: the last finished one), per cohort:
 *        one row per student plus a ready-made csv. Counts days, not hours. A pay period is the
 *        10 weekdays of a 2-week block (payDays); weekdays with no class count as attended.
 *
 * Expected failures (student not found, no class that day) return 200 with ok=false, error and
 * message, so the agent can explain them instead of the workflow failing.
 */
@RestResource(urlMapping='/msimbo/assistant/*')
global without sharing class MSIMBO_AssistantApi {

    @HttpGet
    global static void doGet() {
        RestRequest req = RestContext.request;
        String action = req.requestURI.substringAfterLast('/');
        try {
            if (action == 'cohorts') {
                respond(MSIMBO_AssistantService.cohorts());
            } else if (action == 'period-report') {
                String ps = req.params.get('periodStart');
                respond(MSIMBO_AssistantService.periodReport(String.isBlank(ps) ? null : Date.valueOf(ps)));
            } else if (action == 'staff') {
                respond(MSIMBO_AssistantService.staffReport());
            } else {
                pmdm__ProgramEngagement__c e = MSIMBO_AssistantService.findStudent(
                    req.params.get('slackUserId'), req.params.get('email'));
                if (action == 'attendance') respond(MSIMBO_AssistantService.attendance(e));
                else if (action == 'student') respond(MSIMBO_AssistantService.profile(e));
                else throw new MSIMBO_AssistantService.StudentException('bad_request', 'Unknown path: ' + action);
            }
        } catch (MSIMBO_AssistantService.StudentException ex) {
            respond(new Map<String, Object>{ 'ok' => false, 'error' => ex.code, 'message' => ex.getMessage() });
        }
    }

    @HttpPost
    global static void doPost() {
        try {
            if (!RestContext.request.requestURI.endsWith('/absence')) {
                throw new MSIMBO_AssistantService.StudentException('bad_request', 'Unknown path.');
            }
            Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(RestContext.request.requestBody.toString());
            pmdm__ProgramEngagement__c e = MSIMBO_AssistantService.findStudent(
                (String) body.get('slackUserId'), (String) body.get('email'));
            if (body.get('date') == null) throw new MSIMBO_AssistantService.StudentException('bad_request', 'date is required.');
            respond(MSIMBO_AssistantService.reportAbsence(e, String.valueOf(body.get('date')),
                (String) body.get('kind'), (String) body.get('reason')));
        } catch (MSIMBO_AssistantService.StudentException ex) {
            respond(new Map<String, Object>{ 'ok' => false, 'error' => ex.code, 'message' => ex.getMessage() });
        } catch (JSONException ex) {
            respond(new Map<String, Object>{ 'ok' => false, 'error' => 'bad_request', 'message' => 'Body must be JSON.' });
        }
    }

    static void respond(Map<String, Object> body) {
        RestContext.response.addHeader('Content-Type', 'application/json');
        RestContext.response.responseBody = Blob.valueOf(JSON.serialize(body));
    }
}
