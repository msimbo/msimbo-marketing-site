/**
 * REST API for the Slack onboarding agent (n8n-cloud), called as the n8n integration user.
 *
 *   GET  /services/apexrest/rts/onboarding/student?slackUserId=U123&email=a@b.com
 *        The student's checklist. email is only needed the first time, to link the Slack user.
 *   POST /services/apexrest/rts/onboarding/student
 *        {"slackUserId": "U123", "email": "a@b.com", "key": "MOODLE_LOGIN", "done": true}
 *        Ticks or unticks one item and returns the checklist.
 *   GET  /services/apexrest/rts/onboarding/cohort
 *        Progress for every current RTS student, for reminders and the staff summary.
 *
 * Expected failures (student not found, unknown key) return 200 with ok=false, error and message,
 * so the agent can explain them instead of the workflow failing.
 */
@RestResource(urlMapping='/rts/onboarding/*')
global without sharing class RTS_OnboardingApi {

    @HttpGet
    global static void doGet() {
        RestRequest req = RestContext.request;
        try {
            if (req.requestURI.endsWith('/cohort')) {
                respond(cohortSummary());
            } else {
                pmdm__ProgramEngagement__c e = RTS_OnboardingService.findEngagement(
                    req.params.get('slackUserId'), req.params.get('email'));
                respond(checklist(e));
            }
        } catch (RTS_OnboardingService.StudentException ex) {
            respond(new Map<String, Object>{ 'ok' => false, 'error' => ex.code, 'message' => ex.getMessage() });
        }
    }

    @HttpPost
    global static void doPost() {
        try {
            Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(RestContext.request.requestBody.toString());
            pmdm__ProgramEngagement__c e = RTS_OnboardingService.findEngagement(
                (String) body.get('slackUserId'), (String) body.get('email'));
            String key = (String) body.get('key');
            if (String.isBlank(key)) throw new RTS_OnboardingService.StudentException('bad_request', 'key is required.');
            Boolean done = body.get('done') == null ? true : (Boolean) body.get('done');
            RTS_OnboardingService.setDone(e.Id, key.trim().toUpperCase(), done);
            respond(checklist(e));
        } catch (RTS_OnboardingService.StudentException ex) {
            respond(new Map<String, Object>{ 'ok' => false, 'error' => ex.code, 'message' => ex.getMessage() });
        } catch (JSONException ex) {
            respond(new Map<String, Object>{ 'ok' => false, 'error' => 'bad_request', 'message' => 'Body must be JSON.' });
        }
    }

    static Map<String, Object> checklist(pmdm__ProgramEngagement__c e) {
        Map<String, String> helpByKey = new Map<String, String>();
        for (RTS_Onboarding_Item_Template__mdt t : [SELECT DeveloperName, Help_Text__c FROM RTS_Onboarding_Item_Template__mdt]) {
            helpByKey.put(t.DeveloperName, t.Help_Text__c);
        }
        List<Map<String, Object>> items = new List<Map<String, Object>>();
        Integer done = 0;
        for (RTS_Onboarding_Item__c i : RTS_OnboardingService.items(e.Id)) {
            if (i.Completed__c) done++;
            items.add(new Map<String, Object>{
                'key' => i.Item_Key__c, 'label' => i.Item_Label__c, 'section' => i.Section__c,
                'dueDate' => i.Due_Date__c, 'done' => i.Completed__c, 'overdue' => i.Overdue__c,
                'needsStaffConfirmation' => i.Requires_Staff_Confirmation__c, 'receivedByStaff' => i.Received_By_Staff__c,
                'help' => helpByKey.get(i.Item_Key__c)
            });
        }
        return new Map<String, Object>{
            'ok' => true, 'firstName' => e.pmdm__Contact__r.FirstName, 'cohort' => e.pmdm__ProgramCohort__r.Name,
            'today' => Date.today(), 'done' => done, 'total' => items.size(), 'items' => items
        };
    }

    static Map<String, Object> cohortSummary() {
        Date soon = Date.today().addDays(3);
        List<Map<String, Object>> students = new List<Map<String, Object>>();
        for (pmdm__ProgramEngagement__c e : [
                SELECT Id, pmdm__Contact__r.FirstName, pmdm__Contact__r.LastName, pmdm__Contact__r.Slack_User_Id__c,
                       pmdm__ProgramCohort__r.Name, Onboarding_Items_Done__c, Onboarding_Items_Total__c,
                       (SELECT Item_Key__c, Item_Label__c, Due_Date__c, Completed__c, Overdue__c,
                               Requires_Staff_Confirmation__c, Received_By_Staff__c
                        FROM Onboarding_Items__r ORDER BY Sort_Order__c)
                FROM pmdm__ProgramEngagement__c
                WHERE pmdm__Stage__c IN :RTS_OnboardingService.ACTIVE_STAGES AND Onboarding_Items_Total__c > 0
                ORDER BY pmdm__ProgramCohort__r.Name, pmdm__Contact__r.LastName]) {
            List<Map<String, Object>> overdue = new List<Map<String, Object>>();
            List<Map<String, Object>> dueSoon = new List<Map<String, Object>>();
            List<String> awaitingStaff = new List<String>();
            for (RTS_Onboarding_Item__c i : e.Onboarding_Items__r) {
                Map<String, Object> row = new Map<String, Object>{ 'key' => i.Item_Key__c, 'label' => i.Item_Label__c, 'dueDate' => i.Due_Date__c };
                if (i.Overdue__c) overdue.add(row);
                else if (!i.Completed__c && i.Due_Date__c != null && i.Due_Date__c <= soon) dueSoon.add(row);
                if (i.Requires_Staff_Confirmation__c && i.Completed__c && !i.Received_By_Staff__c) awaitingStaff.add(i.Item_Label__c);
            }
            students.add(new Map<String, Object>{
                'name' => e.pmdm__Contact__r.FirstName + ' ' + e.pmdm__Contact__r.LastName,
                'firstName' => e.pmdm__Contact__r.FirstName,
                'slackUserId' => e.pmdm__Contact__r.Slack_User_Id__c,
                'cohort' => e.pmdm__ProgramCohort__r.Name,
                'done' => e.Onboarding_Items_Done__c, 'total' => e.Onboarding_Items_Total__c,
                'overdue' => overdue, 'dueSoon' => dueSoon, 'documentsAwaitingStaff' => awaitingStaff
            });
        }
        return new Map<String, Object>{ 'ok' => true, 'today' => Date.today(), 'students' => students };
    }

    static void respond(Map<String, Object> body) {
        RestContext.response.addHeader('Content-Type', 'application/json');
        RestContext.response.responseBody = Blob.valueOf(JSON.serialize(body));
    }
}
