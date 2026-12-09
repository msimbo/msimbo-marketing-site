@IsTest
private class RTS_OnboardingServiceTest {

    @TestSetup
    static void setup() {
        pmdm__Program__c program = new pmdm__Program__c(Name = 'ZZTEST Program', pmdm__Status__c = 'Active');
        insert program;
        pmdm__ProgramCohort__c cohort = new pmdm__ProgramCohort__c(
            Name = 'ZZTEST Cohort', pmdm__Program__c = program.Id, pmdm__Status__c = 'Planned',
            pmdm__StartDate__c = Date.newInstance(2026, 11, 2), Assistant_Guide__c = 'rts'
        );
        insert cohort;
        insert new RTS_Cohort__c(Name = 'ZZTEST RTS Cohort', PMM_Cohort__c = cohort.Id, Start_Date__c = Date.newInstance(2026, 11, 2));

        Id personType = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('PersonAccount').getRecordTypeId();
        Account a = new Account(RecordTypeId = personType, FirstName = 'Zz', LastName = 'ZZTEST Onboard', PersonEmail = 'zztest.onboard@example.com');
        insert a;
        Id contactId = [SELECT PersonContactId FROM Account WHERE Id = :a.Id].PersonContactId;
        insert new pmdm__ProgramEngagement__c(
            Name = 'ZZTEST Engagement', pmdm__Program__c = program.Id, pmdm__ProgramCohort__c = cohort.Id,
            pmdm__Contact__c = contactId, pmdm__Role__c = 'Client', pmdm__Stage__c = 'Enrolled'
        );
    }

    static pmdm__ProgramEngagement__c engagement() {
        return [SELECT Id, Onboarding_Items_Total__c, Onboarding_Items_Done__c, RTS_Google_AI_Cert_Earned__c
                FROM pmdm__ProgramEngagement__c WHERE pmdm__Program__r.Name = 'ZZTEST Program'];
    }

    static RTS_Onboarding_Item__c item(String key) {
        return [SELECT Id, Completed__c, Completed_On__c, Completed_Via__c, Received_By_Staff__c, Received_On__c, Due_Date__c
                FROM RTS_Onboarding_Item__c WHERE Program_Engagement__c = :engagement().Id AND Item_Key__c = :key];
    }

    @IsTest
    static void createsItemsWithDueDatesOnEnrolment() {
        Integer templates = [SELECT COUNT() FROM RTS_Onboarding_Item_Template__mdt WHERE Active__c = true];
        System.assert(templates > 0, 'templates should be deployed');
        System.assertEquals(templates, engagement().Onboarding_Items_Total__c);
        // Before Day 1 items are due the Friday before a Monday start.
        System.assertEquals(Date.newInstance(2026, 10, 30), item('MOODLE_LOGIN').Due_Date__c);
        System.assertEquals(0, RTS_OnboardingService.createItems(new Set<Id>{ engagement().Id }), 'running again creates nothing');
    }

    @IsTest
    static void skipsEngagementsOutsideRtsCohorts() {
        pmdm__Program__c other = new pmdm__Program__c(Name = 'ZZTEST Other', pmdm__Status__c = 'Active');
        insert other;
        pmdm__ProgramCohort__c cohort = new pmdm__ProgramCohort__c(Name = 'ZZTEST Other Cohort', pmdm__Program__c = other.Id, pmdm__Status__c = 'Planned');
        insert cohort;
        Id contactId = [SELECT PersonContactId FROM Account WHERE PersonEmail = 'zztest.onboard@example.com'].PersonContactId;
        pmdm__ProgramEngagement__c e = new pmdm__ProgramEngagement__c(Name = 'ZZTEST Other', pmdm__Program__c = other.Id,
            pmdm__ProgramCohort__c = cohort.Id, pmdm__Contact__c = contactId, pmdm__Role__c = 'Client', pmdm__Stage__c = 'Enrolled');
        insert e;
        System.assertEquals(0, [SELECT COUNT() FROM RTS_Onboarding_Item__c WHERE Program_Engagement__c = :e.Id]);
    }

    @IsTest
    static void findsStudentByEmailThenRemembersSlackId() {
        pmdm__ProgramEngagement__c e = RTS_OnboardingService.findEngagement('UZZTEST1', 'zztest.onboard@example.com');
        System.assertEquals(engagement().Id, e.Id);
        System.assertEquals('UZZTEST1', [SELECT Slack_User_Id__pc FROM Account WHERE PersonEmail = 'zztest.onboard@example.com'].Slack_User_Id__pc);
        System.assertEquals(e.Id, RTS_OnboardingService.findEngagement('UZZTEST1', null).Id);
        try {
            RTS_OnboardingService.findEngagement('UZZTEST2', 'zztest.onboard@example.com');
            System.assert(false, 'a second Slack user must not claim the same student');
        } catch (RTS_OnboardingService.StudentException ex) {
            System.assertEquals('conflict', ex.code);
        }
        try {
            RTS_OnboardingService.findEngagement('UZZTEST3', 'nobody@example.com');
            System.assert(false);
        } catch (RTS_OnboardingService.StudentException ex) {
            System.assertEquals('not_found', ex.code);
        }
    }

    @IsTest
    static void studentTickAndUntick() {
        Id e = engagement().Id;
        RTS_OnboardingService.setDone(e, 'MOODLE_LOGIN', true);
        RTS_Onboarding_Item__c i = item('MOODLE_LOGIN');
        System.assert(i.Completed__c);
        System.assertEquals('Slack', i.Completed_Via__c);
        System.assertNotEquals(null, i.Completed_On__c);
        System.assertEquals(1, engagement().Onboarding_Items_Done__c);
        RTS_OnboardingService.setDone(e, 'MOODLE_LOGIN', false);
        i = item('MOODLE_LOGIN');
        System.assert(!i.Completed__c);
        System.assertEquals(null, i.Completed_On__c);
    }

    @IsTest
    static void staffReceivedTicksDoneAndLocksIt() {
        RTS_Onboarding_Item__c i = item('DOC_SSN');
        i.Received_By_Staff__c = true;
        update i;
        i = item('DOC_SSN');
        System.assert(i.Completed__c);
        System.assertEquals('Staff', i.Completed_Via__c);
        System.assertEquals(Date.today(), i.Received_On__c);
        try {
            RTS_OnboardingService.setDone(engagement().Id, 'DOC_SSN', false);
            System.assert(false);
        } catch (RTS_OnboardingService.StudentException ex) {
            System.assertEquals('locked', ex.code);
        }
    }

    @IsTest
    static void certificationTickUpdatesEngagement() {
        RTS_OnboardingService.setDone(engagement().Id, 'CERT_GOOGLE_AI', true);
        System.assert(engagement().RTS_Google_AI_Cert_Earned__c);
        RTS_OnboardingService.setDone(engagement().Id, 'CERT_GOOGLE_AI', false);
        System.assert(!engagement().RTS_Google_AI_Cert_Earned__c);
    }

    static Map<String, Object> call(String method, String path, Map<String, String> params, String body) {
        RestRequest req = new RestRequest();
        req.requestURI = '/services/apexrest/rts/onboarding/' + path;
        req.httpMethod = method;
        if (params != null) req.params.putAll(params);
        if (body != null) req.requestBody = Blob.valueOf(body);
        RestContext.request = req;
        RestContext.response = new RestResponse();
        if (method == 'GET') RTS_OnboardingApi.doGet(); else RTS_OnboardingApi.doPost();
        return (Map<String, Object>) JSON.deserializeUntyped(RestContext.response.responseBody.toString());
    }

    @IsTest
    static void apiEndToEnd() {
        Map<String, Object> r = call('GET', 'student', new Map<String, String>{ 'slackUserId' => 'UZZTEST1', 'email' => 'zztest.onboard@example.com' }, null);
        System.assertEquals(true, r.get('ok'));
        System.assertEquals('Zz', r.get('firstName'));
        System.assertEquals(0, r.get('done'));
        System.assert(((List<Object>) r.get('items')).size() > 0);

        r = call('POST', 'student', null, '{"slackUserId":"UZZTEST1","key":"slack_join","done":true}');
        System.assertEquals(true, r.get('ok'));
        System.assertEquals(1, r.get('done'));

        r = call('POST', 'student', null, '{"slackUserId":"UZZTEST1","key":"NOPE"}');
        System.assertEquals(false, r.get('ok'));
        System.assertEquals('bad_request', r.get('error'));

        r = call('GET', 'student', new Map<String, String>{ 'slackUserId' => 'UNOBODY' }, null);
        System.assertEquals('not_found', r.get('error'));

        r = call('POST', 'student', null, 'not json');
        System.assertEquals('bad_request', r.get('error'));

        r = call('GET', 'cohort', null, null);
        List<Object> students = (List<Object>) r.get('students');
        System.assertEquals(1, students.size());
        Map<String, Object> s = (Map<String, Object>) students[0];
        System.assertEquals('UZZTEST1', s.get('slackUserId'));
    }
}
