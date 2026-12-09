/**
 * Student onboarding checklist for RTS.
 *
 * Each RTS Program Engagement (a Client engagement in a PMM cohort that an RTS Cohort links to)
 * gets one RTS_Onboarding_Item__c per active RTS_Onboarding_Item_Template__mdt, with the due date
 * set from the RTS Cohort's start date. Students tick items through the Slack onboarding agent
 * (RTS_OnboardingApi). For items that need staff confirmation (enrolment documents), the student's
 * tick means "sent" and staff tick Received (Staff), which also ticks Done.
 *
 * Runs without sharing: it is called by the n8n integration user, which has no access to student
 * records, and from triggers, and only touches onboarding items and the two certification fields.
 */
public without sharing class RTS_OnboardingService {

    public static final Set<String> ACTIVE_STAGES = new Set<String>{ 'Enrolled', 'Active' };

    /** Certification items that also tick a field on the Program Engagement. */
    static final Map<String, Schema.SObjectField> CERT_FIELDS = new Map<String, Schema.SObjectField>{
        'CERT_GOOGLE_AI' => pmdm__ProgramEngagement__c.RTS_Google_AI_Cert_Earned__c,
        'CERT_HUBSPOT_REVOPS' => pmdm__ProgramEngagement__c.RTS_HubSpot_Cert_Earned__c
    };

    @TestVisible
    static List<RTS_Onboarding_Item_Template__mdt> templatesOverride;

    static List<RTS_Onboarding_Item_Template__mdt> templates() {
        if (templatesOverride != null) return templatesOverride;
        return [SELECT DeveloperName, Item_Label__c, Section__c, Sort_Order__c, Due_Offset_Days__c,
                       Requires_Staff_Confirmation__c
                FROM RTS_Onboarding_Item_Template__mdt WHERE Active__c = true ORDER BY Sort_Order__c];
    }

    /** After insert on Program Engagement. */
    public static void handleNewEngagements(List<pmdm__ProgramEngagement__c> engagements) {
        Set<Id> ids = new Set<Id>();
        for (pmdm__ProgramEngagement__c e : engagements) {
            if (e.pmdm__Role__c == 'Client' && e.pmdm__ProgramCohort__c != null) ids.add(e.Id);
        }
        if (!ids.isEmpty()) createItems(ids);
    }

    /**
     * Creates the missing checklist items for RTS engagements. Safe to run again: existing items
     * are left alone, so it also backfills engagements and adds templates added later.
     * Returns the number of items created.
     */
    public static Integer createItems(Set<Id> engagementIds) {
        Map<Id, Date> startByPmmCohort = new Map<Id, Date>();
        List<pmdm__ProgramEngagement__c> engagements = [
            SELECT Id, pmdm__ProgramCohort__c FROM pmdm__ProgramEngagement__c
            WHERE Id IN :engagementIds AND pmdm__Role__c = 'Client' AND pmdm__ProgramCohort__c != null];
        Set<Id> cohortIds = new Set<Id>();
        for (pmdm__ProgramEngagement__c e : engagements) cohortIds.add(e.pmdm__ProgramCohort__c);
        for (RTS_Cohort__c rc : [SELECT PMM_Cohort__c, Start_Date__c FROM RTS_Cohort__c
                                 WHERE PMM_Cohort__c IN :cohortIds ORDER BY Start_Date__c NULLS FIRST]) {
            // An RTS Cohort with a start date wins over a stray duplicate without one.
            if (rc.Start_Date__c != null || !startByPmmCohort.containsKey(rc.PMM_Cohort__c)) {
                startByPmmCohort.put(rc.PMM_Cohort__c, rc.Start_Date__c);
            }
        }

        Set<String> existing = new Set<String>();
        for (RTS_Onboarding_Item__c i : [SELECT Unique_Key__c FROM RTS_Onboarding_Item__c WHERE Program_Engagement__c IN :engagementIds]) {
            existing.add(i.Unique_Key__c);
        }

        List<RTS_Onboarding_Item_Template__mdt> tmpl = templates();
        List<RTS_Onboarding_Item__c> items = new List<RTS_Onboarding_Item__c>();
        for (pmdm__ProgramEngagement__c e : engagements) {
            if (!startByPmmCohort.containsKey(e.pmdm__ProgramCohort__c)) continue; // not an RTS cohort
            Date start = startByPmmCohort.get(e.pmdm__ProgramCohort__c);
            for (RTS_Onboarding_Item_Template__mdt t : tmpl) {
                String key = e.Id + ':' + t.DeveloperName;
                if (existing.contains(key)) continue;
                items.add(new RTS_Onboarding_Item__c(
                    Program_Engagement__c = e.Id,
                    Name = t.Item_Label__c.abbreviate(80),
                    Item_Key__c = t.DeveloperName,
                    Unique_Key__c = key,
                    Item_Label__c = t.Item_Label__c,
                    Section__c = t.Section__c,
                    Sort_Order__c = t.Sort_Order__c,
                    Requires_Staff_Confirmation__c = t.Requires_Staff_Confirmation__c,
                    Due_Date__c = (start == null || t.Due_Offset_Days__c == null) ? null : start.addDays(t.Due_Offset_Days__c.intValue())
                ));
            }
        }
        insert items;
        return items.size();
    }

    /** Before insert/update on RTS Onboarding Item: keeps the dates and Received/Done in step. */
    public static void beforeSave(List<RTS_Onboarding_Item__c> items, Map<Id, RTS_Onboarding_Item__c> oldMap) {
        for (RTS_Onboarding_Item__c i : items) {
            RTS_Onboarding_Item__c old = oldMap == null ? null : oldMap.get(i.Id);
            Boolean wasReceived = old != null && old.Received_By_Staff__c;
            if (i.Received_By_Staff__c && !wasReceived) {
                if (i.Received_On__c == null) i.Received_On__c = Date.today();
                if (!i.Completed__c) {
                    i.Completed__c = true;
                    i.Completed_Via__c = 'Staff';
                }
            } else if (!i.Received_By_Staff__c && wasReceived) {
                i.Received_On__c = null;
            }
            Boolean wasDone = old != null && old.Completed__c;
            if (i.Completed__c && !wasDone) {
                if (i.Completed_On__c == null) i.Completed_On__c = Datetime.now();
                // Ticked in Salesforce rather than through the API.
                if (old != null && i.Completed_Via__c == old.Completed_Via__c) i.Completed_Via__c = 'Staff';
                if (i.Completed_Via__c == null) i.Completed_Via__c = 'Staff';
            } else if (!i.Completed__c && wasDone) {
                i.Completed_On__c = null;
                i.Completed_Via__c = null;
            }
        }
    }

    /** After update on RTS Onboarding Item: copies certification ticks to the Program Engagement. */
    public static void syncCertifications(List<RTS_Onboarding_Item__c> items, Map<Id, RTS_Onboarding_Item__c> oldMap) {
        Map<Id, pmdm__ProgramEngagement__c> updates = new Map<Id, pmdm__ProgramEngagement__c>();
        for (RTS_Onboarding_Item__c i : items) {
            Schema.SObjectField f = CERT_FIELDS.get(i.Item_Key__c);
            if (f == null || i.Completed__c == oldMap.get(i.Id).Completed__c) continue;
            pmdm__ProgramEngagement__c e = updates.get(i.Program_Engagement__c);
            if (e == null) {
                e = new pmdm__ProgramEngagement__c(Id = i.Program_Engagement__c);
                updates.put(e.Id, e);
            }
            e.put(f, i.Completed__c);
        }
        update updates.values();
    }

    // ---------------------------------------------------------------- student lookup (for the API)

    public class StudentException extends Exception {
        public String code;
        public StudentException(String code, String message) {
            this(message);
            this.code = code;
        }
    }

    /**
     * The student's current engagement (see MSIMBO_AssistantService.findStudent), provided it has
     * an onboarding checklist.
     */
    public static pmdm__ProgramEngagement__c findEngagement(String slackUserId, String email) {
        pmdm__ProgramEngagement__c e;
        try {
            e = MSIMBO_AssistantService.findStudent(slackUserId, email);
        } catch (MSIMBO_AssistantService.StudentException ex) {
            throw new StudentException(ex.code, ex.getMessage());
        }
        if (e.Onboarding_Items_Total__c == null || e.Onboarding_Items_Total__c == 0) {
            throw new StudentException('not_found', 'This student has no onboarding checklist.');
        }
        return e;
    }

    public static List<RTS_Onboarding_Item__c> items(Id engagementId) {
        return [SELECT Item_Key__c, Item_Label__c, Section__c, Due_Date__c, Completed__c, Requires_Staff_Confirmation__c,
                       Received_By_Staff__c, Overdue__c
                FROM RTS_Onboarding_Item__c WHERE Program_Engagement__c = :engagementId ORDER BY Sort_Order__c];
    }

    public static void setDone(Id engagementId, String key, Boolean done) {
        List<RTS_Onboarding_Item__c> rows = [SELECT Id, Completed__c, Received_By_Staff__c FROM RTS_Onboarding_Item__c
                                             WHERE Program_Engagement__c = :engagementId AND Item_Key__c = :key LIMIT 1];
        if (rows.isEmpty()) throw new StudentException('bad_request', 'Unknown item key: ' + key);
        RTS_Onboarding_Item__c i = rows[0];
        if (!done && i.Received_By_Staff__c) {
            throw new StudentException('locked', 'Staff have already marked this document as received, so it cannot be unticked.');
        }
        if (i.Completed__c == done) return;
        i.Completed__c = done;
        i.Completed_Via__c = done ? 'Slack' : null;
        update i;
    }
}
