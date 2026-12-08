/**
 * Gives every enrolled learner one paid stipend day for each program holiday, as a
 * Service Delivery flagged Paid_Holiday__c (Day_Credit__c = 1, no hours, no status),
 * so the stipend reports count it automatically. Safe to re-run: never duplicates.
 * Runs nightly via RTS_PaidHolidaySchedulable and only credits holidays up to today.
 * Add new holiday dates to HOLIDAYS.
 */
public with sharing class RTS_PaidHolidayService implements Schedulable {

    public static final List<Date> HOLIDAYS = new List<Date>{
        Date.newInstance(2026, 11, 11), // Veterans Day
        Date.newInstance(2026, 11, 25), // No class (day before Thanksgiving)
        Date.newInstance(2026, 11, 26), // Thanksgiving
        Date.newInstance(2026, 11, 27), // Day after Thanksgiving
        Date.newInstance(2026, 12, 24), // Winter break
        Date.newInstance(2026, 12, 25), // Christmas
        Date.newInstance(2026, 12, 28), // Winter break
        Date.newInstance(2026, 12, 29), // Winter break
        Date.newInstance(2026, 12, 30), // Winter break
        Date.newInstance(2026, 12, 31), // Winter break
        Date.newInstance(2027, 1, 1),   // New Year's Day
        Date.newInstance(2027, 1, 18),  // MLK Day
        Date.newInstance(2027, 2, 15)   // Presidents Day
    };

    public void execute(SchedulableContext sc) {
        createCredits(Date.today());
    }

    /** Returns the number of credits created. */
    public static Integer createCredits(Date upTo) {
        List<Date> due = new List<Date>();
        for (Date h : HOLIDAYS) {
            if (h <= upTo) {
                due.add(h);
            }
        }
        if (due.isEmpty()) {
            return 0;
        }
        List<pmdm__Service__c> services = [SELECT Id FROM pmdm__Service__c WHERE Name = 'RTS Foundations' LIMIT 1];
        Id serviceId = services.isEmpty() ? null : services[0].Id;
        if (serviceId == null) {
            return 0;
        }

        Set<String> existing = new Set<String>();
        for (pmdm__ServiceDelivery__c d : [
            SELECT pmdm__ProgramEngagement__c, pmdm__DeliveryDate__c FROM pmdm__ServiceDelivery__c
            WHERE Paid_Holiday__c = true AND pmdm__DeliveryDate__c IN :due
        ]) {
            existing.add(d.pmdm__ProgramEngagement__c + '|' + d.pmdm__DeliveryDate__c);
        }

        List<pmdm__ServiceDelivery__c> toInsert = new List<pmdm__ServiceDelivery__c>();
        for (pmdm__ProgramEngagement__c e : [
            SELECT Id, pmdm__Contact__c, pmdm__Contact__r.Name, pmdm__StartDate__c, pmdm__EndDate__c,
                   pmdm__ProgramCohort__r.pmdm__StartDate__c, pmdm__ProgramCohort__r.pmdm__EndDate__c
            FROM pmdm__ProgramEngagement__c
            WHERE pmdm__ProgramCohort__r.Name LIKE 'RTS Cohort%'
              AND pmdm__Stage__c IN ('Enrolled', 'Withdrawn', 'Completed')
        ]) {
            for (Date h : due) {
                Boolean inCohort = e.pmdm__ProgramCohort__r.pmdm__StartDate__c <= h
                    && e.pmdm__ProgramCohort__r.pmdm__EndDate__c >= h;
                Boolean engaged = (e.pmdm__StartDate__c == null || e.pmdm__StartDate__c <= h)
                    && (e.pmdm__EndDate__c == null || e.pmdm__EndDate__c >= h);
                if (inCohort && engaged && !existing.contains(e.Id + '|' + h)) {
                    toInsert.add(new pmdm__ServiceDelivery__c(
                        Name = e.pmdm__Contact__r.Name + ' ' + String.valueOf(h) + ': Paid Holiday',
                        pmdm__Service__c = serviceId,
                        pmdm__ProgramEngagement__c = e.Id,
                        pmdm__Contact__c = e.pmdm__Contact__c,
                        pmdm__DeliveryDate__c = h,
                        Paid_Holiday__c = true
                    ));
                }
            }
        }
        insert toInsert;
        return toInsert.size();
    }
}
