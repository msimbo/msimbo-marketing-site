@IsTest
private class MSIMBO_AssistantServiceTest {

    static final String TZ = 'America/New_York';

    @TestSetup
    static void setup() {
        pmdm__Program__c program = new pmdm__Program__c(Name = 'ZZTEST Assistant Program', pmdm__Status__c = 'Active');
        insert program;
        pmdm__ProgramCohort__c cohort = new pmdm__ProgramCohort__c(
            Name = 'ZZTEST Assistant Cohort', pmdm__Program__c = program.Id, pmdm__Status__c = 'Active',
            pmdm__StartDate__c = Date.today().addDays(-14), pmdm__EndDate__c = Date.today().addDays(60),
            Assistant_Guide__c = 'rts', Slack_Channel__c = 'zztest-cohort', Coordinator__c = UserInfo.getUserId()
        );
        insert cohort;
        pmdm__Service__c service = new pmdm__Service__c(Name = 'ZZTEST Class', pmdm__Program__c = program.Id, pmdm__Status__c = 'Active');
        insert service;
        pmdm__ServiceSchedule__c schedule = new pmdm__ServiceSchedule__c(
            Name = 'ZZTEST Assistant Schedule', pmdm__Service__c = service.Id, Program_Cohort__c = cohort.Id);
        insert schedule;
        Datetime now = Datetime.now();
        insert new List<pmdm__ServiceSession__c>{
            session(schedule.Id, 'ZZTEST past 1', now.addDays(-3)),
            session(schedule.Id, 'ZZTEST past 2', now.addDays(-2)),
            session(schedule.Id, 'ZZTEST future', now.addDays(3))
        };

        Id personType = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('PersonAccount').getRecordTypeId();
        Account a = new Account(RecordTypeId = personType, FirstName = 'Zz', LastName = 'ZZTEST Assistant', PersonEmail = 'zztest.assistant@example.com');
        insert a;
        Id contactId = [SELECT PersonContactId FROM Account WHERE Id = :a.Id].PersonContactId;
        insert new pmdm__ProgramEngagement__c(
            Name = 'ZZTEST Assistant Engagement', pmdm__Program__c = program.Id, pmdm__ProgramCohort__c = cohort.Id,
            pmdm__Contact__c = contactId, pmdm__Role__c = 'Client', pmdm__Stage__c = 'Enrolled'
        );
    }

    static pmdm__ServiceSession__c session(Id scheduleId, String name, Datetime start) {
        return new pmdm__ServiceSession__c(Name = name, pmdm__ServiceSchedule__c = scheduleId, pmdm__Status__c = 'Pending',
            pmdm__SessionStart__c = start, pmdm__SessionEnd__c = start.addHours(6));
    }

    static pmdm__ServiceSession__c sessionNamed(String name) {
        return [SELECT Id, pmdm__SessionStart__c, pmdm__ServiceSchedule__r.pmdm__Service__c FROM pmdm__ServiceSession__c WHERE Name = :name];
    }

    static pmdm__ProgramEngagement__c student() {
        return MSIMBO_AssistantService.findStudent('UZZASSIST', 'zztest.assistant@example.com');
    }

    static String localDay(pmdm__ServiceSession__c s) {
        return s.pmdm__SessionStart__c.format('yyyy-MM-dd', TZ);
    }

    @IsTest
    static void profileShowsCohortAndLinksSlack() {
        Map<String, Object> p = MSIMBO_AssistantService.profile(student());
        System.assertEquals('Zz', p.get('firstName'));
        Map<String, Object> cohort = (Map<String, Object>) p.get('cohort');
        System.assertEquals('rts', cohort.get('guide'));
        System.assertEquals('zztest-cohort', cohort.get('slackChannel'));
        System.assertEquals('UZZASSIST', [SELECT Slack_User_Id__pc FROM Account WHERE PersonEmail = 'zztest.assistant@example.com'].Slack_User_Id__pc);
        System.assertEquals(p.get('firstName'), MSIMBO_AssistantService.profile(MSIMBO_AssistantService.findStudent('UZZASSIST', null)).get('firstName'));
    }

    @IsTest
    static void cohortWithoutGuideIsNotServed() {
        update new pmdm__ProgramCohort__c(Id = [SELECT Id FROM pmdm__ProgramCohort__c WHERE Name = 'ZZTEST Assistant Cohort'].Id, Assistant_Guide__c = null);
        try {
            student();
            System.assert(false, 'students in cohorts without a guide are not served');
        } catch (MSIMBO_AssistantService.StudentException ex) {
            System.assertEquals('not_found', ex.code);
        }
    }

    @IsTest
    static void attendanceCountsSessionsHeld() {
        pmdm__ProgramEngagement__c e = student();
        pmdm__ServiceSession__c past1 = sessionNamed('ZZTEST past 1');
        insert new pmdm__ServiceDelivery__c(Name = 'ZZTEST delivery', pmdm__ServiceSession__c = past1.Id,
            pmdm__Service__c = past1.pmdm__ServiceSchedule__r.pmdm__Service__c, pmdm__ProgramEngagement__c = e.Id,
            pmdm__Contact__c = e.pmdm__Contact__c, pmdm__DeliveryDate__c = Date.valueOf(localDay(past1)),
            pmdm__AttendanceStatus__c = 'Present', Time_In__c = past1.pmdm__SessionStart__c);

        Map<String, Object> a = MSIMBO_AssistantService.attendance(e);
        System.assertEquals(2, a.get('sessionsHeld'));
        System.assertEquals(1, a.get('present'));
        System.assertEquals(1, a.get('notRecorded'));
        System.assertEquals(1, a.get('missingCheckout'));
        System.assertEquals(2, ((List<Object>) a.get('recent')).size());
    }

    @IsTest
    static void absentRecordsExcusedAbsenceAndTask() {
        pmdm__ProgramEngagement__c e = student();
        pmdm__ServiceSession__c future = sessionNamed('ZZTEST future');
        Map<String, Object> r = MSIMBO_AssistantService.reportAbsence(e, localDay(future), 'absent', 'Doctor appointment');
        System.assertEquals(true, r.get('recordedAsExcusedAbsence'));
        pmdm__ServiceDelivery__c d = [SELECT pmdm__AttendanceStatus__c, pmdm__Quantity__c FROM pmdm__ServiceDelivery__c WHERE pmdm__ServiceSession__c = :future.Id];
        System.assertEquals('Excused Absence', d.pmdm__AttendanceStatus__c);
        Task t = [SELECT OwnerId, ActivityDate, Subject, Description FROM Task WHERE WhoId = :e.pmdm__Contact__c];
        System.assertEquals(UserInfo.getUserId(), t.OwnerId);
        System.assertEquals(Date.valueOf(localDay(future)), t.ActivityDate);
        System.assert(t.Description.contains('Doctor appointment'));

        System.assertEquals(1, ((List<Object>) MSIMBO_AssistantService.attendance(e).get('reportedAbsences')).size());
        Map<String, Object> again = MSIMBO_AssistantService.reportAbsence(e, localDay(future), 'absent', null);
        System.assertEquals(false, again.get('recordedAsExcusedAbsence'), 'no second delivery');
        System.assertEquals(1, [SELECT COUNT() FROM pmdm__ServiceDelivery__c WHERE pmdm__ServiceSession__c = :future.Id]);
    }

    @IsTest
    static void lateOnlyCreatesTask() {
        pmdm__ProgramEngagement__c e = student();
        pmdm__ServiceSession__c future = sessionNamed('ZZTEST future');
        MSIMBO_AssistantService.reportAbsence(e, localDay(future), 'late', 'Bus');
        System.assertEquals(0, [SELECT COUNT() FROM pmdm__ServiceDelivery__c WHERE pmdm__ServiceSession__c = :future.Id]);
        System.assertEquals(1, [SELECT COUNT() FROM Task WHERE WhoId = :e.pmdm__Contact__c]);
    }

    @IsTest
    static void absenceRejectsDaysWithoutClassAndBadInput() {
        pmdm__ProgramEngagement__c e = student();
        String noClass = Datetime.now().addDays(10).format('yyyy-MM-dd', TZ);
        for (List<String> input : new List<List<String>>{
                new List<String>{ noClass, 'absent', 'no_class' },
                new List<String>{ 'tomorrow', 'absent', 'bad_request' },
                new List<String>{ noClass, 'sick', 'bad_request' },
                new List<String>{ Datetime.now().addDays(90).format('yyyy-MM-dd', TZ), 'absent', 'bad_request' } }) {
            try {
                MSIMBO_AssistantService.reportAbsence(e, input[0], input[1], null);
                System.assert(false, 'expected ' + input[2]);
            } catch (MSIMBO_AssistantService.StudentException ex) {
                System.assertEquals(input[2], ex.code);
            }
        }
    }

    @IsTest
    static void periodReportCountsDaysAndFlagsRisk() {
        pmdm__ProgramEngagement__c e = student();
        pmdm__ServiceSession__c past1 = sessionNamed('ZZTEST past 1');
        insert new pmdm__ServiceDelivery__c(Name = 'ZZTEST delivery', pmdm__ServiceSession__c = past1.Id,
            pmdm__Service__c = past1.pmdm__ServiceSchedule__r.pmdm__Service__c, pmdm__ProgramEngagement__c = e.Id,
            pmdm__Contact__c = e.pmdm__Contact__c, pmdm__DeliveryDate__c = Date.valueOf(localDay(past1)),
            pmdm__AttendanceStatus__c = 'Late', Time_In__c = past1.pmdm__SessionStart__c);

        // Default: the last finished period (cohort started 14 days ago, so period 1).
        Map<String, Object> report = MSIMBO_AssistantService.periodReport(null);
        Map<String, Object> cohort = findCohort(report, 'ZZTEST Assistant Cohort');
        System.assertEquals(2, cohort.get('classDays'));
        System.assertEquals(10, cohort.get('payDays'), 'a pay period is 10 weekdays');
        Integer noClass = (Integer) cohort.get('noClassPaidDays');
        System.assert(noClass >= 8, 'weekdays without a class are paid days');
        Map<String, Object> row = (Map<String, Object>) ((List<Object>) cohort.get('students'))[0];
        System.assertEquals(1 + noClass, row.get('daysAttended'), 'late counts as attended, plus the no-class days');
        System.assertEquals(1, row.get('unexcusedAbsences'), 'no record = unexcused');
        System.assertEquals(0, row.get('excusedAbsences'));
        System.assertEquals(false, row.get('atRisk'));
        System.assertEquals(1, row.get('openCheckouts'));
        System.assert(((String) cohort.get('csv')).contains('ZZTEST Assistant'));

        // Excused absence is not an unexcused day.
        pmdm__ServiceSession__c past2 = sessionNamed('ZZTEST past 2');
        insert new pmdm__ServiceDelivery__c(Name = 'ZZTEST excused', pmdm__ServiceSession__c = past2.Id,
            pmdm__Service__c = past2.pmdm__ServiceSchedule__r.pmdm__Service__c, pmdm__ProgramEngagement__c = e.Id,
            pmdm__Contact__c = e.pmdm__Contact__c, pmdm__DeliveryDate__c = Date.valueOf(localDay(past2)),
            pmdm__AttendanceStatus__c = 'Excused Absence');
        String start = String.valueOf(Date.today().addDays(-14));
        Map<String, Object> viaApi = call('GET', 'period-report', new Map<String, String>{ 'periodStart' => start }, null);
        Map<String, Object> row2 = (Map<String, Object>) ((List<Object>) findCohort(viaApi, 'ZZTEST Assistant Cohort').get('students'))[0];
        System.assertEquals(1, row2.get('excusedAbsences'));
        System.assertEquals(0, row2.get('unexcusedAbsences'));
        System.assertEquals(0, row2.get('cumulativeUnexcused'));
    }

    @IsTest
    static void periodReportKeepsLearnersWhoLeftAfterThePeriod() {
        pmdm__ProgramEngagement__c e = [SELECT Id FROM pmdm__ProgramEngagement__c WHERE pmdm__ProgramCohort__r.Name = 'ZZTEST Assistant Cohort' LIMIT 1];
        String start = String.valueOf(Date.today().addDays(-14));
        // Left after the period ended: still listed, with every no-class day.
        update new pmdm__ProgramEngagement__c(Id = e.Id, pmdm__Stage__c = 'Withdrawn', pmdm__EndDate__c = Date.today());
        Map<String, Object> cohort = findCohort(MSIMBO_AssistantService.periodReport(Date.valueOf(start)), 'ZZTEST Assistant Cohort');
        List<Object> rows = (List<Object>) cohort.get('students');
        System.assertEquals(1, rows.size(), 'withdrawn after the period is still reported');
        System.assertEquals(cohort.get('noClassPaidDays'), ((Map<String, Object>) rows[0]).get('daysAttended'));
        // Left before the period started: not listed.
        update new pmdm__ProgramEngagement__c(Id = e.Id, pmdm__EndDate__c = Date.today().addDays(-20));
        cohort = findCohort(MSIMBO_AssistantService.periodReport(Date.valueOf(start)), 'ZZTEST Assistant Cohort');
        System.assertEquals(0, ((List<Object>) cohort.get('students')).size());
    }

    static Map<String, Object> findCohort(Map<String, Object> report, String name) {
        for (Object o : (List<Object>) report.get('cohorts')) {
            Map<String, Object> c = (Map<String, Object>) o;
            if (c.get('cohort') == name) return c;
        }
        System.assert(false, 'cohort not in report');
        return null;
    }

    static Map<String, Object> call(String method, String path, Map<String, String> params, String body) {
        RestRequest req = new RestRequest();
        req.requestURI = '/services/apexrest/msimbo/assistant/' + path;
        req.httpMethod = method;
        if (params != null) req.params.putAll(params);
        if (body != null) req.requestBody = Blob.valueOf(body);
        RestContext.request = req;
        RestContext.response = new RestResponse();
        if (method == 'GET') MSIMBO_AssistantApi.doGet(); else MSIMBO_AssistantApi.doPost();
        return (Map<String, Object>) JSON.deserializeUntyped(RestContext.response.responseBody.toString());
    }

    @IsTest
    static void apiEndToEnd() {
        Map<String, String> who = new Map<String, String>{ 'slackUserId' => 'UZZASSIST', 'email' => 'zztest.assistant@example.com' };
        System.assertEquals(true, call('GET', 'student', who, null).get('ok'));
        System.assertEquals(2, call('GET', 'attendance', who, null).get('sessionsHeld'));
        System.assertEquals('not_found', call('GET', 'student', new Map<String, String>{ 'slackUserId' => 'UNOBODY' }, null).get('error'));
        System.assertEquals('bad_request', call('GET', 'nope', who, null).get('error'));

        String day = localDay(sessionNamed('ZZTEST future'));
        Map<String, Object> r = call('POST', 'absence', null, '{"slackUserId":"UZZASSIST","date":"' + day + '","kind":"absent"}');
        System.assertEquals(true, r.get('ok'));
        System.assertEquals('bad_request', call('POST', 'absence', null, 'not json').get('error'));
        System.assertEquals('bad_request', call('POST', 'absence', null, '{"slackUserId":"UZZASSIST"}').get('error'));

        Map<String, Object> cohorts = call('GET', 'cohorts', null, null);
        Boolean seen = false;
        for (Object o : (List<Object>) cohorts.get('cohorts')) {
            Map<String, Object> c = (Map<String, Object>) o;
            if (c.get('name') == 'ZZTEST Assistant Cohort') {
                seen = true;
                System.assertEquals(day, c.get('nextClassDate'));
            }
        }
        System.assert(seen);

        Map<String, Object> staff = call('GET', 'staff', null, null);
        Integer students = 0;
        for (Object o : (List<Object>) staff.get('cohorts')) {
            Map<String, Object> c = (Map<String, Object>) o;
            if (c.get('name') == 'ZZTEST Assistant Cohort') students = ((List<Object>) c.get('students')).size();
        }
        System.assertEquals(1, students);
    }
}
