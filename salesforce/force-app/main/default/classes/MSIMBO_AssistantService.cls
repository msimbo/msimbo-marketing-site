/**
 * Data for the MSIMBO Assistant in Slack (n8n-cloud Agent), across MSIMBO programs.
 *
 * A student is a Client Program Engagement, in an active stage, in a PMM cohort whose
 * Assistant Guide is set. Students are matched by Slack user ID, or by email the first time
 * (the Slack user ID is then saved on the Person Account). Attendance comes from the Service
 * Sessions of the cohort's Service Schedules and the student's Service Deliveries, which the
 * check-in app writes.
 *
 * Runs without sharing: it is called by the n8n integration user, which has no access to
 * student records.
 */
public without sharing class MSIMBO_AssistantService {

    public static final Set<String> ACTIVE_STAGES = new Set<String>{ 'Enrolled', 'Active' };
    /** Learners who left; the period report still lists them for periods they were enrolled in. */
    public static final Set<String> ENDED_STAGES = new Set<String>{ 'Withdrawn', 'Completed' };
    public static final String TIME_ZONE = 'America/New_York';
    static final Map<String, String> ABSENCE_KINDS = new Map<String, String>{
        'absent' => 'Absent', 'late' => 'Late', 'leaving_early' => 'Leaving early'
    };

    public class StudentException extends Exception {
        public String code;
        public StudentException(String code, String message) {
            this(message);
            this.code = code;
        }
    }

    // ---------------------------------------------------------------- students

    /**
     * The student's current engagement, found by Slack user ID, or by email the first time
     * (which then links the Slack user ID to the Person Account).
     */
    public static pmdm__ProgramEngagement__c findStudent(String slackUserId, String email) {
        if (String.isBlank(slackUserId)) throw new StudentException('bad_request', 'slackUserId is required.');
        List<Account> accounts = [SELECT Id, PersonContactId, Slack_User_Id__pc FROM Account
                                  WHERE IsPersonAccount = true AND Slack_User_Id__pc = :slackUserId LIMIT 1];
        if (accounts.isEmpty() && String.isNotBlank(email)) {
            accounts = [SELECT Id, PersonContactId, Slack_User_Id__pc FROM Account
                        WHERE IsPersonAccount = true AND PersonEmail = :email.trim() ORDER BY CreatedDate DESC];
        }
        pmdm__ProgramEngagement__c found;
        Account match;
        for (Account a : accounts) {
            pmdm__ProgramEngagement__c e = currentEngagement(a.PersonContactId);
            if (e != null) {
                found = e;
                match = a;
                break;
            }
        }
        if (found == null) {
            throw new StudentException('not_found', 'No current MSIMBO student matches this Slack user'
                + (String.isBlank(email) ? '.' : ' or ' + email + '.'));
        }
        if (match.Slack_User_Id__pc == null) {
            update new Account(Id = match.Id, Slack_User_Id__pc = slackUserId);
        } else if (match.Slack_User_Id__pc != slackUserId) {
            throw new StudentException('conflict', 'That email belongs to a student already linked to a different Slack account.');
        }
        return found;
    }

    static pmdm__ProgramEngagement__c currentEngagement(Id contactId) {
        List<pmdm__ProgramEngagement__c> rows = [
            SELECT Id, pmdm__Stage__c, pmdm__Contact__c, pmdm__Contact__r.FirstName, pmdm__Contact__r.LastName,
                   pmdm__Contact__r.Email, pmdm__Program__r.Name, pmdm__ProgramCohort__c,
                   pmdm__ProgramCohort__r.Name, pmdm__ProgramCohort__r.pmdm__StartDate__c,
                   pmdm__ProgramCohort__r.pmdm__EndDate__c, pmdm__ProgramCohort__r.Assistant_Guide__c,
                   pmdm__ProgramCohort__r.Slack_Channel__c, pmdm__ProgramCohort__r.Moodle_Course_Id__c,
                   pmdm__ProgramCohort__r.Coordinator__c, pmdm__ProgramCohort__r.Coordinator__r.Name,
                   Onboarding_Items_Done__c, Onboarding_Items_Total__c
            FROM pmdm__ProgramEngagement__c
            WHERE pmdm__Contact__c = :contactId AND pmdm__Role__c = 'Client' AND pmdm__Stage__c IN :ACTIVE_STAGES
              AND pmdm__ProgramCohort__r.Assistant_Guide__c != null
            ORDER BY CreatedDate DESC LIMIT 1];
        return rows.isEmpty() ? null : rows[0];
    }

    public static Map<String, Object> profile(pmdm__ProgramEngagement__c e) {
        return new Map<String, Object>{
            'ok' => true,
            'firstName' => e.pmdm__Contact__r.FirstName,
            'email' => e.pmdm__Contact__r.Email,
            'program' => e.pmdm__Program__r.Name,
            'stage' => e.pmdm__Stage__c,
            'today' => today(),
            'cohort' => cohortInfo(e.pmdm__ProgramCohort__r, e.pmdm__ProgramCohort__c),
            'onboarding' => new Map<String, Object>{
                'done' => e.Onboarding_Items_Done__c, 'total' => e.Onboarding_Items_Total__c }
        };
    }

    static Map<String, Object> cohortInfo(pmdm__ProgramCohort__c c, Id cohortId) {
        Date start = c.pmdm__StartDate__c;
        Integer week = (start == null || today() < start) ? null : start.daysBetween(today()) / 7 + 1;
        return new Map<String, Object>{
            'id' => cohortId, 'name' => c.Name, 'guide' => c.Assistant_Guide__c,
            'slackChannel' => c.Slack_Channel__c, 'moodleCourseId' => c.Moodle_Course_Id__c,
            'startDate' => start, 'endDate' => c.pmdm__EndDate__c, 'weekNumber' => week
        };
    }

    // ---------------------------------------------------------------- attendance

    static List<pmdm__ServiceSession__c> sessions(Set<Id> cohortIds, Date fromDate, Date toDate) {
        // Widened by a day each side, then filtered on the Eastern date.
        Datetime fromTime = Datetime.newInstanceGmt(fromDate.addDays(-1), Time.newInstance(0, 0, 0, 0));
        Datetime toTime = Datetime.newInstanceGmt(toDate.addDays(2), Time.newInstance(0, 0, 0, 0));
        List<pmdm__ServiceSession__c> result = new List<pmdm__ServiceSession__c>();
        for (pmdm__ServiceSession__c s : [
                SELECT Id, Name, pmdm__SessionStart__c, pmdm__SessionEnd__c, Delivery_Mode__c,
                       pmdm__ServiceSchedule__r.Program_Cohort__c, pmdm__ServiceSchedule__r.pmdm__Service__c,
                       pmdm__ServiceSchedule__r.pmdm__Service__r.Name
                FROM pmdm__ServiceSession__c
                WHERE pmdm__ServiceSchedule__r.Program_Cohort__c IN :cohortIds AND pmdm__Status__c != 'Canceled'
                  AND pmdm__SessionStart__c >= :fromTime AND pmdm__SessionStart__c < :toTime
                ORDER BY pmdm__SessionStart__c]) {
            Date d = localDate(s.pmdm__SessionStart__c);
            if (d >= fromDate && d <= toDate) result.add(s);
        }
        return result;
    }

    public static Map<String, Object> attendance(pmdm__ProgramEngagement__c e) {
        Id cohortId = e.pmdm__ProgramCohort__c;
        Date start = e.pmdm__ProgramCohort__r.pmdm__StartDate__c == null ? today().addDays(-200) : e.pmdm__ProgramCohort__r.pmdm__StartDate__c;
        Date endDate = e.pmdm__ProgramCohort__r.pmdm__EndDate__c == null ? today().addDays(200) : e.pmdm__ProgramCohort__r.pmdm__EndDate__c;
        List<pmdm__ServiceSession__c> all = sessions(new Set<Id>{ cohortId }, start, endDate);
        Map<Id, pmdm__ServiceDelivery__c> bySession = new Map<Id, pmdm__ServiceDelivery__c>();
        for (pmdm__ServiceDelivery__c d : deliveries(new Set<Id>{ e.pmdm__Contact__c }, all)) bySession.put(d.pmdm__ServiceSession__c, d);
        Map<String, Object> result = summarise(all, bySession, 10);
        result.put('ok', true);
        result.put('firstName', e.pmdm__Contact__r.FirstName);
        result.put('cohort', e.pmdm__ProgramCohort__r.Name);
        result.put('today', today());
        return result;
    }

    static List<pmdm__ServiceDelivery__c> deliveries(Set<Id> contactIds, List<pmdm__ServiceSession__c> sessionList) {
        return [SELECT Id, pmdm__Contact__c, pmdm__ServiceSession__c, pmdm__AttendanceStatus__c, Attendance_Mode__c,
                       Time_In__c, Time_Out__c, pmdm__Quantity__c
                FROM pmdm__ServiceDelivery__c
                WHERE pmdm__Contact__c IN :contactIds AND pmdm__ServiceSession__c IN :sessionList];
    }

    /**
     * Totals for the sessions held so far, the last few sessions in detail, and absences the
     * student has already reported for upcoming sessions.
     */
    static Map<String, Object> summarise(List<pmdm__ServiceSession__c> all, Map<Id, pmdm__ServiceDelivery__c> bySession, Integer recentCount) {
        Datetime now = Datetime.now();
        Integer held = 0, present = 0, late = 0, leftEarly = 0, excused = 0, unexcused = 0, notRecorded = 0, missingCheckout = 0;
        Decimal hours = 0;
        List<Map<String, Object>> recent = new List<Map<String, Object>>();
        List<Object> reported = new List<Object>();
        for (pmdm__ServiceSession__c s : all) {
            pmdm__ServiceDelivery__c d = bySession.get(s.Id);
            if (s.pmdm__SessionStart__c > now) {
                if (d != null && d.pmdm__AttendanceStatus__c == 'Excused Absence') reported.add(localDate(s.pmdm__SessionStart__c));
                continue;
            }
            Boolean ended = s.pmdm__SessionEnd__c == null || s.pmdm__SessionEnd__c <= now;
            String status = d == null ? (ended ? 'Not recorded' : 'Not checked in yet') : d.pmdm__AttendanceStatus__c;
            if (ended || d != null) held++;
            if (status == 'Present') present++;
            else if (status == 'Late') late++;
            else if (status == 'Left Early') leftEarly++;
            else if (status == 'Excused Absence') excused++;
            else if (status == 'Unexcused Absence') unexcused++;
            else if (status == 'Not recorded') notRecorded++;
            Boolean noCheckout = d != null && d.Time_In__c != null && d.Time_Out__c == null && ended;
            if (noCheckout) missingCheckout++;
            if (d != null && d.pmdm__Quantity__c != null) hours += d.pmdm__Quantity__c;
            recent.add(new Map<String, Object>{
                'date' => localDate(s.pmdm__SessionStart__c), 'session' => s.pmdm__ServiceSchedule__r.pmdm__Service__r.Name,
                'status' => status, 'mode' => d == null ? s.Delivery_Mode__c : d.Attendance_Mode__c,
                'timeIn' => clock(d == null ? null : d.Time_In__c), 'timeOut' => clock(d == null ? null : d.Time_Out__c),
                'hours' => d == null ? null : d.pmdm__Quantity__c, 'missingCheckout' => noCheckout
            });
        }
        while (recent.size() > recentCount) recent.remove(0);
        return new Map<String, Object>{
            'sessionsHeld' => held, 'present' => present, 'late' => late, 'leftEarly' => leftEarly,
            'excusedAbsence' => excused, 'unexcusedAbsence' => unexcused, 'notRecorded' => notRecorded,
            'missingCheckout' => missingCheckout, 'hours' => hours, 'recent' => recent, 'reportedAbsences' => reported
        };
    }

    // ---------------------------------------------------------------- absence notices

    /**
     * Records a student's notice. Absent: an Excused Absence Service Delivery on that day's
     * session (the check-in app fills it in if they come after all). Late or leaving early: no
     * delivery, as the check-in app records the actual times. Either way the cohort coordinator
     * gets a task dated that day.
     */
    public static Map<String, Object> reportAbsence(pmdm__ProgramEngagement__c e, String dateText, String kind, String reason) {
        kind = kind == null ? 'absent' : kind.trim().toLowerCase();
        if (!ABSENCE_KINDS.containsKey(kind)) throw new StudentException('bad_request', 'kind must be absent, late or leaving_early.');
        Date day;
        try {
            day = Date.valueOf(dateText.trim());
        } catch (Exception ex) {
            throw new StudentException('bad_request', 'date must be YYYY-MM-DD.');
        }
        if (day < today().addDays(-7) || day > today().addDays(60)) {
            throw new StudentException('bad_request', 'The date must be within the last week or the next 60 days.');
        }
        List<pmdm__ServiceSession__c> found = sessions(new Set<Id>{ e.pmdm__ProgramCohort__c }, day, day);
        if (found.isEmpty()) throw new StudentException('no_class', 'There is no class on ' + day.format() + '.');
        pmdm__ServiceSession__c s = found[0];

        Boolean recorded = false;
        if (kind == 'absent') {
            List<pmdm__ServiceDelivery__c> existing = deliveries(new Set<Id>{ e.pmdm__Contact__c }, found);
            if (!existing.isEmpty() && existing[0].Time_In__c != null) {
                throw new StudentException('already_checked_in', 'You already checked in for that class.');
            }
            if (existing.isEmpty()) {
                insert new pmdm__ServiceDelivery__c(
                    Name = (s.pmdm__ServiceSchedule__r.pmdm__Service__r.Name + ' ' + String.valueOf(day)).abbreviate(80),
                    pmdm__Service__c = s.pmdm__ServiceSchedule__r.pmdm__Service__c,
                    pmdm__ServiceSession__c = s.Id,
                    pmdm__ProgramEngagement__c = e.Id,
                    pmdm__Contact__c = e.pmdm__Contact__c,
                    pmdm__DeliveryDate__c = day,
                    pmdm__AttendanceStatus__c = 'Excused Absence',
                    pmdm__Quantity__c = 0
                );
                recorded = true;
            }
        }

        String label = ABSENCE_KINDS.get(kind);
        Task t = new Task(
            WhoId = e.pmdm__Contact__c,
            Subject = ('Absence notice: ' + label + ' ' + Datetime.newInstance(day, Time.newInstance(12, 0, 0, 0)).format('EEE MMM d')).abbreviate(255),
            Description = 'Reported in Slack through the MSIMBO Assistant.\nReason: ' + (String.isBlank(reason) ? '(not given)' : reason.trim())
                + (recorded ? '\nRecorded as Excused Absence on the class session; change it if needed.' : ''),
            ActivityDate = day,
            Status = 'Not Started',
            Priority = 'Normal'
        );
        if (e.pmdm__ProgramCohort__r.Coordinator__c != null) t.OwnerId = e.pmdm__ProgramCohort__r.Coordinator__c;
        insert t;

        return new Map<String, Object>{
            'ok' => true, 'date' => day, 'kind' => kind, 'session' => s.pmdm__ServiceSchedule__r.pmdm__Service__r.Name,
            'sessionStart' => clock(s.pmdm__SessionStart__c), 'recordedAsExcusedAbsence' => recorded,
            'coordinator' => e.pmdm__ProgramCohort__r.Coordinator__r == null ? null : e.pmdm__ProgramCohort__r.Coordinator__r.Name
        };
    }

    // ---------------------------------------------------------------- cohorts and staff

    static List<pmdm__ProgramCohort__c> activeCohorts() {
        Date soon = today().addDays(14);
        Date t = today();
        return [SELECT Id, Name, pmdm__StartDate__c, pmdm__EndDate__c, Assistant_Guide__c, Slack_Channel__c,
                       Moodle_Course_Id__c, Coordinator__c, Coordinator__r.Name
                FROM pmdm__ProgramCohort__c
                WHERE Assistant_Guide__c != null AND (pmdm__StartDate__c = null OR pmdm__StartDate__c <= :soon)
                  AND (pmdm__EndDate__c = null OR pmdm__EndDate__c >= :t)
                ORDER BY pmdm__StartDate__c];
    }

    /** Cohorts the assistant serves, with whether there is class today and the next class day. */
    public static Map<String, Object> cohorts() {
        List<pmdm__ProgramCohort__c> served = activeCohorts();
        Map<Id, List<pmdm__ServiceSession__c>> byCohort = new Map<Id, List<pmdm__ServiceSession__c>>();
        for (pmdm__ProgramCohort__c c : served) byCohort.put(c.Id, new List<pmdm__ServiceSession__c>());
        for (pmdm__ServiceSession__c s : sessions(byCohort.keySet(), today(), today().addDays(21))) {
            byCohort.get(s.pmdm__ServiceSchedule__r.Program_Cohort__c).add(s);
        }
        List<Object> result = new List<Object>();
        for (pmdm__ProgramCohort__c c : served) {
            Map<String, Object> info = cohortInfo(c, c.Id);
            Map<String, Object> todayClass;
            Date nextClass;
            for (pmdm__ServiceSession__c s : byCohort.get(c.Id)) {
                Date d = localDate(s.pmdm__SessionStart__c);
                if (d == today() && todayClass == null) {
                    todayClass = new Map<String, Object>{
                        'session' => s.pmdm__ServiceSchedule__r.pmdm__Service__r.Name, 'mode' => s.Delivery_Mode__c,
                        'start' => clock(s.pmdm__SessionStart__c), 'end' => clock(s.pmdm__SessionEnd__c) };
                } else if (d > today() && nextClass == null) {
                    nextClass = d;
                }
            }
            info.put('classToday', todayClass != null);
            info.put('todayClass', todayClass);
            info.put('nextClassDate', nextClass);
            result.add(info);
        }
        return new Map<String, Object>{ 'ok' => true, 'today' => today(), 'weekday' => Datetime.now().format('EEEE', TIME_ZONE), 'cohorts' => result };
    }

    /** Every current student in the assistant's cohorts: onboarding and attendance, for staff. */
    public static Map<String, Object> staffReport() {
        List<pmdm__ProgramCohort__c> cohortList = activeCohorts();
        Map<Id, pmdm__ProgramCohort__c> cohortsById = new Map<Id, pmdm__ProgramCohort__c>(cohortList);
        Date earliest = today().addDays(-200), latest = today().addDays(60);
        List<pmdm__ServiceSession__c> all = sessions(cohortsById.keySet(), earliest, latest);
        Map<Id, List<pmdm__ServiceSession__c>> sessionsByCohort = new Map<Id, List<pmdm__ServiceSession__c>>();
        for (Id cid : cohortsById.keySet()) sessionsByCohort.put(cid, new List<pmdm__ServiceSession__c>());
        for (pmdm__ServiceSession__c s : all) {
            // Sessions before the cohort starts (e.g. check-in demos) don't count.
            Date start = cohortsById.get(s.pmdm__ServiceSchedule__r.Program_Cohort__c).pmdm__StartDate__c;
            if (start == null || localDate(s.pmdm__SessionStart__c) >= start) {
                sessionsByCohort.get(s.pmdm__ServiceSchedule__r.Program_Cohort__c).add(s);
            }
        }

        List<pmdm__ProgramEngagement__c> engagements = [
            SELECT Id, pmdm__Contact__c, pmdm__Contact__r.FirstName, pmdm__Contact__r.LastName,
                   pmdm__Contact__r.Slack_User_Id__c, pmdm__ProgramCohort__c, Onboarding_Items_Done__c, Onboarding_Items_Total__c,
                   (SELECT Item_Label__c, Completed__c, Overdue__c, Requires_Staff_Confirmation__c, Received_By_Staff__c
                    FROM Onboarding_Items__r ORDER BY Sort_Order__c)
            FROM pmdm__ProgramEngagement__c
            WHERE pmdm__ProgramCohort__c IN :cohortsById.keySet() AND pmdm__Role__c = 'Client' AND pmdm__Stage__c IN :ACTIVE_STAGES
            ORDER BY pmdm__Contact__r.LastName];
        Set<Id> contactIds = new Set<Id>();
        for (pmdm__ProgramEngagement__c e : engagements) contactIds.add(e.pmdm__Contact__c);
        Map<String, pmdm__ServiceDelivery__c> deliveryByKey = new Map<String, pmdm__ServiceDelivery__c>();
        for (pmdm__ServiceDelivery__c d : deliveries(contactIds, all)) deliveryByKey.put(d.pmdm__Contact__c + ':' + d.pmdm__ServiceSession__c, d);

        Map<Id, List<Object>> studentsByCohort = new Map<Id, List<Object>>();
        for (pmdm__ProgramEngagement__c e : engagements) {
            Map<Id, pmdm__ServiceDelivery__c> bySession = new Map<Id, pmdm__ServiceDelivery__c>();
            for (pmdm__ServiceSession__c s : sessionsByCohort.get(e.pmdm__ProgramCohort__c)) {
                pmdm__ServiceDelivery__c d = deliveryByKey.get(e.pmdm__Contact__c + ':' + s.Id);
                if (d != null) bySession.put(s.Id, d);
            }
            List<String> overdue = new List<String>(), awaiting = new List<String>();
            for (RTS_Onboarding_Item__c i : e.Onboarding_Items__r) {
                if (i.Overdue__c) overdue.add(i.Item_Label__c);
                if (i.Requires_Staff_Confirmation__c && i.Completed__c && !i.Received_By_Staff__c) awaiting.add(i.Item_Label__c);
            }
            if (!studentsByCohort.containsKey(e.pmdm__ProgramCohort__c)) studentsByCohort.put(e.pmdm__ProgramCohort__c, new List<Object>());
            studentsByCohort.get(e.pmdm__ProgramCohort__c).add(new Map<String, Object>{
                'name' => e.pmdm__Contact__r.FirstName + ' ' + e.pmdm__Contact__r.LastName,
                'slackUserId' => e.pmdm__Contact__r.Slack_User_Id__c,
                'onboarding' => new Map<String, Object>{ 'done' => e.Onboarding_Items_Done__c, 'total' => e.Onboarding_Items_Total__c,
                    'overdue' => overdue, 'documentsAwaitingStaff' => awaiting },
                'attendance' => summarise(sessionsByCohort.get(e.pmdm__ProgramCohort__c), bySession, 5)
            });
        }
        List<Object> result = new List<Object>();
        for (pmdm__ProgramCohort__c c : cohortList) {
            Map<String, Object> info = cohortInfo(c, c.Id);
            info.put('students', studentsByCohort.containsKey(c.Id) ? studentsByCohort.get(c.Id) : new List<Object>());
            result.add(info);
        }
        return new Map<String, Object>{ 'ok' => true, 'today' => today(), 'cohorts' => result };
    }

    // ---------------------------------------------------------------- biweekly attendance (pay) report

    public static final Integer AT_RISK_ABSENCES = 3;      // at risk when MORE than this many unexcused days
    static final Set<String> ATTENDED_STATUSES = new Set<String>{ 'Present', 'Late', 'Left Early' };

    /**
     * Attendance by DAY for one pay period per cohort, for the biweekly email to program staff.
     * Periods are 14-day blocks counted from the cohort start date. periodStart picks the block that
     * contains that date; without it, the most recent block that has finished.
     *
     * A pay period is 10 days: every weekday (Mon-Fri) in the block, within the cohort dates
     * (William Watkins, 2026-11-30). A weekday with no class (holiday, Thanksgiving, winter break)
     * is a paid day for every student, so it counts as attended.
     * A class day is attended if the student has any Present / Late / Left Early delivery that day,
     * excused if they only have an Excused Absence, and unexcused otherwise (including no record at all).
     * Learners who withdrew or finished are listed for any period that overlaps their engagement,
     * counted only up to their end date.
     * At risk = more than AT_RISK_ABSENCES unexcused class days from cohort start through the period end.
     */
    public static Map<String, Object> periodReport(Date periodStart) {
        List<Object> result = new List<Object>();
        for (pmdm__ProgramCohort__c c : activeCohorts()) {
            if (c.pmdm__StartDate__c == null) continue;
            Integer index = periodStart != null ? c.pmdm__StartDate__c.daysBetween(periodStart) / 14
                                                : c.pmdm__StartDate__c.daysBetween(today()) / 14 - 1;
            if (periodStart != null && periodStart < c.pmdm__StartDate__c) continue;
            if (index < 0) continue;                       // cohort has not finished a period yet
            Date periodFrom = c.pmdm__StartDate__c.addDays(index * 14), periodTo = periodFrom.addDays(13);
            if (periodTo >= today() && periodStart == null) continue;
            result.add(cohortPeriod(c, periodFrom, periodTo, periodTo >= today()));
        }
        return new Map<String, Object>{ 'ok' => true, 'today' => today(), 'cohorts' => result };
    }

    static Map<String, Object> cohortPeriod(pmdm__ProgramCohort__c c, Date periodFrom, Date periodTo, Boolean partial) {
        // Class days from cohort start through the period end (cumulative absences need the earlier days).
        List<pmdm__ServiceSession__c> all = sessions(new Set<Id>{ c.Id }, c.pmdm__StartDate__c, periodTo);
        Map<Id, Date> dayOfSession = new Map<Id, Date>();
        Set<Date> classDays = new Set<Date>(), periodDays = new Set<Date>(), scheduledDays = new Set<Date>();
        Datetime now = Datetime.now();
        for (pmdm__ServiceSession__c s : all) {
            Date d = localDate(s.pmdm__SessionStart__c);
            scheduledDays.add(d);
            if (s.pmdm__SessionStart__c > now) continue;   // not held yet
            dayOfSession.put(s.Id, d);
            classDays.add(d);
            if (d >= periodFrom) periodDays.add(d);
        }
        // Pay days: the weekdays of the period (up to today, within the cohort dates).
        // Those with no class scheduled are paid for everyone.
        Integer payDays = 0, noClassDays = 0;
        List<Date> noClassDates = new List<Date>();
        Date lastDay = periodTo < today() ? periodTo : today();
        if (c.pmdm__EndDate__c != null && c.pmdm__EndDate__c < lastDay) lastDay = c.pmdm__EndDate__c;
        for (Date d = periodFrom; d <= lastDay; d = d.addDays(1)) {
            if (!isWeekday(d)) continue;
            if (periodDays.contains(d)) payDays++;
            else if (!scheduledDays.contains(d)) { payDays++; noClassDays++; noClassDates.add(d); }
            // a scheduled class later today is not counted yet
        }
        List<pmdm__ProgramEngagement__c> engagements = [
            SELECT Id, pmdm__Contact__c, pmdm__Contact__r.FirstName, pmdm__Contact__r.LastName, pmdm__Contact__r.Email,
                   pmdm__Contact__r.Slack_User_Id__c, pmdm__Stage__c, pmdm__EndDate__c
            FROM pmdm__ProgramEngagement__c
            WHERE pmdm__ProgramCohort__c = :c.Id AND pmdm__Role__c = 'Client'
              AND (pmdm__Stage__c IN :ACTIVE_STAGES
                   OR (pmdm__Stage__c IN :ENDED_STAGES AND pmdm__EndDate__c >= :periodFrom))
            ORDER BY pmdm__Contact__r.LastName, pmdm__Contact__r.FirstName];
        Set<Id> contactIds = new Set<Id>();
        for (pmdm__ProgramEngagement__c e : engagements) contactIds.add(e.pmdm__Contact__c);
        // Per student, per day: the best status seen (attended > excused).
        Map<Id, Map<Date, String>> dayStatus = new Map<Id, Map<Date, String>>();
        Map<Id, Integer> openCheckouts = new Map<Id, Integer>();
        for (pmdm__ServiceDelivery__c d : deliveries(contactIds, all)) {
            Date day = dayOfSession.get(d.pmdm__ServiceSession__c);
            if (day == null) continue;
            if (!dayStatus.containsKey(d.pmdm__Contact__c)) dayStatus.put(d.pmdm__Contact__c, new Map<Date, String>());
            Map<Date, String> m = dayStatus.get(d.pmdm__Contact__c);
            String cur = m.get(day), st = d.pmdm__AttendanceStatus__c;
            Boolean attended = ATTENDED_STATUSES.contains(st);
            if (attended) m.put(day, 'A');
            else if (st == 'Excused Absence' && cur != 'A') m.put(day, 'E');
            if (day >= periodFrom && d.Time_In__c != null && d.Time_Out__c == null) {
                openCheckouts.put(d.pmdm__Contact__c, (openCheckouts.containsKey(d.pmdm__Contact__c) ? openCheckouts.get(d.pmdm__Contact__c) : 0) + 1);
            }
        }
        List<Object> rows = new List<Object>();
        List<String> csv = new List<String>{ 'Cohort,Pay period start,Pay period end,First name,Last name,Email,Pay days,Class days,No-class paid days,Days attended,Excused absences,Unexcused absences,Cumulative unexcused,At risk,Open check-outs' };
        Integer atRiskCount = 0;
        for (pmdm__ProgramEngagement__c e : engagements) {
            Map<Date, String> m = dayStatus.containsKey(e.pmdm__Contact__c) ? dayStatus.get(e.pmdm__Contact__c) : new Map<Date, String>();
            Integer attended = 0, excused = 0, unexcused = 0, cumulative = 0;
            // A learner who withdrew or finished counts only up to their end date.
            Date until = ACTIVE_STAGES.contains(e.pmdm__Stage__c) ? null : e.pmdm__EndDate__c;
            for (Date d : classDays) {
                if (until != null && d > until) continue;
                String st = m.get(d);
                if (st != 'A' && st != 'E') cumulative++;
                if (!periodDays.contains(d)) continue;
                if (st == 'A') attended++;
                else if (st == 'E') excused++;
                else unexcused++;
            }
            for (Date d : noClassDates) {
                if (until == null || d <= until) attended++;
            }
            Boolean atRisk = cumulative > AT_RISK_ABSENCES;
            if (atRisk) atRiskCount++;
            Integer open = openCheckouts.containsKey(e.pmdm__Contact__c) ? openCheckouts.get(e.pmdm__Contact__c) : 0;
            rows.add(new Map<String, Object>{
                'firstName' => e.pmdm__Contact__r.FirstName, 'lastName' => e.pmdm__Contact__r.LastName,
                'email' => e.pmdm__Contact__r.Email, 'slackUserId' => e.pmdm__Contact__r.Slack_User_Id__c,
                'payDays' => payDays, 'classDays' => periodDays.size(), 'noClassPaidDays' => noClassDays, 'daysAttended' => attended,
                'excusedAbsences' => excused, 'unexcusedAbsences' => unexcused,
                'cumulativeUnexcused' => cumulative, 'atRisk' => atRisk, 'openCheckouts' => open });
            csv.add(String.join(new List<String>{ csvCell(c.Name), String.valueOf(periodFrom), String.valueOf(periodTo),
                csvCell(e.pmdm__Contact__r.FirstName), csvCell(e.pmdm__Contact__r.LastName), csvCell(e.pmdm__Contact__r.Email),
                String.valueOf(payDays), String.valueOf(periodDays.size()), String.valueOf(noClassDays), String.valueOf(attended), String.valueOf(excused), String.valueOf(unexcused),
                String.valueOf(cumulative), atRisk ? 'YES' : 'no', String.valueOf(open) }, ','));
        }
        return new Map<String, Object>{
            'cohortId' => c.Id, 'cohort' => c.Name, 'periodStart' => periodFrom, 'periodEnd' => periodTo, 'partialPeriod' => partial,
            'payDays' => payDays, 'classDays' => periodDays.size(), 'noClassPaidDays' => noClassDays, 'students' => rows, 'studentCount' => rows.size(),
            'atRiskCount' => atRiskCount, 'coordinator' => c.Coordinator__r.Name, 'csv' => String.join(csv, '\n') + '\n' };
    }

    static Boolean isWeekday(Date d) {
        // 2024-01-01 was a Monday.
        Integer dow = Math.mod(Date.newInstance(2024, 1, 1).daysBetween(d), 7);
        if (dow < 0) dow += 7;
        return dow < 5;
    }

    static String csvCell(String v) {
        if (v == null) return '';
        String s = v.replace('"', '""');
        return (s.contains(',') || s.contains('"') || s.contains('\n')) ? '"' + s + '"' : s;
    }

    // ---------------------------------------------------------------- helpers

    public static Date today() {
        return Date.valueOf(Datetime.now().format('yyyy-MM-dd', TIME_ZONE));
    }

    static Date localDate(Datetime t) {
        return Date.valueOf(t.format('yyyy-MM-dd', TIME_ZONE));
    }

    static String clock(Datetime t) {
        return t == null ? null : t.format('h:mm a', TIME_ZONE);
    }
}
