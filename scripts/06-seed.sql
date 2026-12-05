/* =====================================================================================================
   06-seed.sql  --  SYNTHETIC DEMO DATA for the Recruitment database.   *** NOT REAL PEOPLE OR POSITIONS ***

   Every person, position, reference and file below is invented. Markers so it can be found and removed:
     Positions.PositionNumber LIKE 'SYN-%'      Files.Description = 'SYNTHETIC seed file'
     Accounts.Email LIKE '%.applicant@example.com'      DepartmentMembers.LoginID in the 02-catbert.ps1 seed list
   Applicant accounts all use the password  Passw0rd!   Dates are relative to the day you run it.

   Idempotent: does nothing if any SYN-% position exists (06-seed.ps1 -Reset removes the data first).
   Physical files (C:\uploads\<FileID>) are written by 06-seed.ps1 after this script runs.
   ===================================================================================================== */
SET NOCOUNT ON;
IF EXISTS (SELECT 1 FROM dbo.Positions WHERE PositionNumber LIKE 'SYN-%')
BEGIN
    PRINT 'Synthetic seed already present - nothing to do (06-seed.ps1 -Reset to reseed).';
    SET NOEXEC ON;     -- skip every following batch
END
GO
IF NOT EXISTS (SELECT 1 FROM dbo.FileTypes WHERE FileType = 'JobDescription') OR NOT EXISTS (SELECT 1 FROM dbo.MemberTypes WHERE MemberTypeID = 4)
    THROW 50000, 'Lookup data missing - run 03-database.ps1 first.', 1;
IF NOT EXISTS (SELECT 1 FROM CATBERT.dbo.Login WHERE LoginID = N'chair01')
    THROW 50001, 'Synthetic CATBERT users missing - run 02-catbert.ps1 first.', 1;
GO
/* ---------- helper temp procs (session-scoped) ---------- */
CREATE PROCEDURE #AddFile
    @FileType nvarchar(50), @FileName nvarchar(100), @Label nvarchar(100), @FileID int OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ft int = (SELECT FileTypeID FROM dbo.FileTypes WHERE FileType = @FileType);
    IF @ft IS NULL THROW 50010, 'Unknown FileType', 1;
    INSERT dbo.Files (FileTypeID, FileName, Label, Description) VALUES (@ft, @FileName, @Label, 'SYNTHETIC seed file');
    SET @FileID = SCOPE_IDENTITY();
END
GO
CREATE PROCEDURE #AddAppFile
    @ApplicationID int, @FileType nvarchar(50), @FileName nvarchar(100), @Label nvarchar(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id int;
    EXEC #AddFile @FileType, @FileName, @Label, @id OUTPUT;
    INSERT dbo.ApplicationFiles (ApplicationID, FileID) VALUES (@ApplicationID, @id);
END
GO
CREATE PROCEDURE #AddApplicant
    @Email nvarchar(50), @First nvarchar(50), @Last nvarchar(50), @City nvarchar(50), @State nvarchar(50), @Country nvarchar(50),
    @ProfileID int OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    -- CreatedBy NULL is what usp_InsertAccount stores for self-registered applicants.
    INSERT dbo.Accounts (Email, Password, PasswordFormat, PasswordSalt, PasswordQuestion, PasswordAnswer, CreatedBy, isActive)
    VALUES (@Email, N'Passw0rd!', 0, N'c3ludGhldGljLXNhbHQ=', N'Synthetic account: favorite color?', N'blue', NULL, 1);
    DECLARE @acct int = SCOPE_IDENTITY();
    INSERT dbo.AccountTracking (AccountID, TrackingTypeID, ActionDate)
    SELECT @acct, TrackingTypeID, DATEADD(day, -30, GETDATE()) FROM dbo.TrackingType WHERE RTRIM(TrackingType) = N'Create';
    INSERT dbo.Profiles (AccountID, FirstName, MiddleName, LastName, Address1, Address2, City, State, Zip, Country, CountryCode, Phone, LastUpdated)
    VALUES (@acct, @First, NULL, @Last, N'100 Example Way', NULL, @City, @State, N'00000', @Country, N'1', N'555-0100', GETDATE());
    SET @ProfileID = SCOPE_IDENTITY();
END
GO
CREATE PROCEDURE #AddApplication
    @PositionID int, @ProfileID int, @Email nvarchar(50), @Submitted bit, @SubmittedDaysAgo int = NULL,
    @ShortList bit = 0, @NoConsideration bit = 0, @GetReferences bit = 0, @Complete bit = 1, @ApplicationID int OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dbo.Applications (PositionID, ProfileID, PublicationsComplete, ReferencesComplete, CoverLetterComplete, ShortList,
                             NoConsideration, GetReferences, Submitted, SubmitDate, LastUpdated, Email)
    VALUES (@PositionID, @ProfileID, @Complete, @Complete, @Complete, @ShortList, @NoConsideration, @GetReferences, @Submitted,
            CASE WHEN @Submitted = 1 THEN DATEADD(day, -ISNULL(@SubmittedDaysAgo, 1), GETDATE()) END,
            DATEADD(day, -ISNULL(@SubmittedDaysAgo, 1), GETDATE()), @Email);
    SET @ApplicationID = SCOPE_IDENTITY();
END
GO
CREATE PROCEDURE #CompleteSteps
    @ApplicationID int, @CurTitle nvarchar(100), @CurInst nvarchar(100), @Degree nvarchar(50), @EduInst nvarchar(100),
    @Gender nvarchar(50) = NULL, @Ethnicity nvarchar(200) = NULL, @Source nvarchar(50) = NULL, @SourceOther nvarchar(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dbo.CurrentPosition (ApplicationID, Title, Department, Institution, Address1, City, State, Zip, Country, Complete)
    VALUES (@ApplicationID, @CurTitle, N'Example Department', @CurInst, N'1 Research Drive', N'Exampleville', N'CA', N'00000', N'USA', 1);
    INSERT dbo.Education (ApplicationID, Date, Institution, Discipline, ResearchField, Advisor, Complete)
    VALUES (@ApplicationID, DATEADD(year, -4, GETDATE()), @EduInst, @Degree, N'Synthetic research field', N'Dr. Example Advisor', 1);
    INSERT dbo.Survey (ApplicationID, GenderID, EthnicityID, TribalAffiliation, Complete)
    VALUES (@ApplicationID,
            (SELECT GenderID FROM dbo.Gender WHERE Gender = @Gender),
            (SELECT EthnicityID FROM dbo.Ethnicity WHERE Ethnicity = @Ethnicity),
            NULL, 1);
    DECLARE @survey int = SCOPE_IDENTITY();
    IF @Source IS NOT NULL
        INSERT dbo.SurveyXRecruitmentSrc (SurveyID, RecruitmentSrcID, RecruitmentSrcOther)
        SELECT @survey, RecruitmentSrcID, @SourceOther FROM dbo.RecruitmentSrc WHERE RecruitmentSrc = @Source;
END
GO
CREATE PROCEDURE #AddReference
    @ApplicationID int, @Title nvarchar(50), @First nvarchar(50), @Last nvarchar(50), @Inst nvarchar(50), @Email nvarchar(100),
    @SentDaysAgo int = NULL, @Unsolicited bit = 0, @UploadID nvarchar(50) = NULL, @WithLetter bit = 0, @Complete bit = 1
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @fid int = NULL, @fname nvarchar(100) = N'Letter of recommendation - ' + @Last + N'.pdf';
    IF @WithLetter = 1 EXEC #AddFile 'LetterOfRec', @fname, NULL, @fid OUTPUT;
    INSERT dbo.[References] (ApplicationID, Title, FirstName, MiddleName, LastName, Acad_Title, Expertise, Dept, Institution,
                             Address1, Address2, City, State, Zip, Country, CountryCode, AreaCode, Phone, Email,
                             SentEmail, EmailDate, UnsolicitedReference, UnsolicitedEmailDate, UploadID, Complete, ReferenceFileID)
    VALUES (@ApplicationID, @Title, @First, NULL, @Last, N'Professor', N'Synthetic expertise', N'Example Department', @Inst,
            N'1 Example Plaza', NULL, N'Exampleville', N'CA', N'00000', N'USA', N'1', NULL, N'555-0199', @Email,
            CASE WHEN @SentDaysAgo IS NULL THEN 0 ELSE 1 END,
            CASE WHEN @SentDaysAgo IS NULL THEN NULL ELSE DATEADD(day, -@SentDaysAgo, GETDATE()) END,
            @Unsolicited, CASE WHEN @Unsolicited = 1 THEN DATEADD(day, -2, GETDATE()) END,
            @UploadID, @Complete, @fid);
END
GO
CREATE PROCEDURE #AddCommittee
    @PositionID int, @LoginID nvarchar(50), @Fis char(4), @MemberTypeID int
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @dm int = (SELECT TOP 1 DepartmentMemberID FROM dbo.DepartmentMembers WHERE LoginID = @LoginID AND DepartmentFIS = @Fis);
    IF @dm IS NULL
    BEGIN
        INSERT dbo.DepartmentMembers (DepartmentFIS, OtherDepartmentName, LoginID, FirstName, LastName, Inactive)
        SELECT @Fis, NULL, @LoginID, u.FirstName, u.LastName, 0
        FROM CATBERT.dbo.Login l JOIN CATBERT.dbo.Users u ON u.UserID = l.UserID WHERE l.LoginID = @LoginID;
        IF @@ROWCOUNT = 0 THROW 50020, 'Committee login not found in CATBERT', 1;
        SET @dm = SCOPE_IDENTITY();
    END
    INSERT dbo.PositionCommittee (PositionID, DepartmentMemberID, MemberTypeID) VALUES (@PositionID, @dm, @MemberTypeID);
END
GO
/* ---------- the scenario (single batch, single transaction) ---------- */
SET XACT_ABORT ON;
DECLARE @today datetime = CAST(CAST(GETDATE() AS date) AS datetime);
DECLARE @ttRef int = (SELECT TemplateTypeID FROM dbo.TemplateTypes WHERE TemplateType = 'Reference');
DECLARE @refText nvarchar(max) =
      N'Dear {ReferenceName},<br/><br/>{ApplicantName} has applied for {PositionTitle} in {PrimaryDepartment} and listed you as a reference. '
    + N'Please upload your letter (PDF) by {Deadline}.<br/>{UploadLink}<br/><br/>Questions: {PositionContact}, {PositionContactEmail}, {PositionContactPhone}'
    + N'<br/><br/>[SYNTHETIC TEST TEMPLATE - {Date}]';
DECLARE @p1 int, @p2 int, @p3 int, @p4 int, @fDesc int, @fPlan int, @fFinal int, @tpl int;
DECLARE @prDana int, @prLee int, @prParker int, @prSidney int, @prSam int;
DECLARE @aDana int, @aLee int, @aParker int, @aSidney int, @aSam int;

BEGIN TRAN;

-- department themes for the seeded departments (CSS classes exist in departmentstyles.css)
INSERT dbo.DeptXTheme (DepartmentFIS, ThemeName)
SELECT v.fis, v.theme FROM (VALUES ('CHEM', 'CHEMstyle'), ('APLS', 'APLSstyle'), ('AANS', 'AANSstyle')) v(fis, theme)
WHERE NOT EXISTS (SELECT 1 FROM dbo.DeptXTheme d WHERE d.DepartmentFIS = v.fis);

/* ---- SYN-CHEM-101 ---- */
EXEC #AddFile 'JobDescription', N'SYN-CHEM-101 position description.pdf', N'Position Description', @fDesc OUTPUT;
EXEC #AddFile 'SearchPlan',     N'SYN-CHEM-101 search plan.pdf',          N'Search Plan',          @fPlan OUTPUT;
INSERT dbo.Templates (TemplateText, TemplateTypeID) VALUES (@refText, @ttRef); SET @tpl = SCOPE_IDENTITY();
INSERT dbo.Positions (PositionTitle, PositionNumber, ShortDescription, DescriptionFile, SearchPlanFile, FinalRecruitmentReportFile,
                      DatePosted, Deadline, AllowApps, NumReferences, NumPublications, HR_Rep, HR_Phone, HR_Email,
                      CommitteeView, FacultyView, Vote, FinalVote, Closed, AdminAccepted, TemplateID, PrimaryDepartmentFIS)
VALUES (N'Assistant Professor of Synthetic Chemistry', N'SYN-CHEM-101',
        N'[SYNTHETIC] Tenure-track position in synthetic organic chemistry. Teaching at undergraduate and graduate level; independent research program expected.',
        @fDesc, @fPlan, NULL, DATEADD(day, -20, @today), DATEADD(day, 30, @today), 1, 3, 3,
        N'Casey Chemmanager (Synthetic)', N'530-555-0101', N'rmchem@example.edu', 1, 1, 0, 0, 0, 1, @tpl, 'CHEM');
SET @p1 = SCOPE_IDENTITY();
INSERT dbo.PosXDept (PositionID, DepartmentFIS, PrimaryDept) VALUES (@p1, 'CHEM', 1);
INSERT dbo.PosXFileTypes (PositionID, FileTypeID) SELECT @p1, FileTypeID FROM dbo.FileTypes WHERE FileType IN ('CV', 'CoverLetter', 'ResearchInterests', 'TeachingInterests', 'Publication');
INSERT dbo.PosXSteps (PositionID, StepID) VALUES (@p1, 0), (@p1, 1), (@p1, 2), (@p1, 3);   -- ApplicationStepType: CurrentPosition, Education, Survey, References
EXEC #AddCommittee @p1, N'chair01', 'CHEM', 2;   -- CommitteeChair
EXEC #AddCommittee @p1, N'comm01',  'CHEM', 1;   -- CommitteeMember
EXEC #AddCommittee @p1, N'fac01',   'CHEM', 3;   -- FacultyMember
EXEC #AddCommittee @p1, N'rev01',   'AANS', 4;   -- Reviewer

/* ---- SYN-PLS-201 ---- */
EXEC #AddFile 'JobDescription', N'SYN-PLS-201 position description.pdf', N'Position Description', @fDesc OUTPUT;
EXEC #AddFile 'SearchPlan',     N'SYN-PLS-201 search plan.pdf',          N'Search Plan',          @fPlan OUTPUT;
INSERT dbo.Templates (TemplateText, TemplateTypeID) VALUES (@refText, @ttRef); SET @tpl = SCOPE_IDENTITY();
INSERT dbo.Positions (PositionTitle, PositionNumber, ShortDescription, DescriptionFile, SearchPlanFile, FinalRecruitmentReportFile,
                      DatePosted, Deadline, AllowApps, NumReferences, NumPublications, HR_Rep, HR_Phone, HR_Email,
                      CommitteeView, FacultyView, Vote, FinalVote, Closed, AdminAccepted, TemplateID, PrimaryDepartmentFIS)
VALUES (N'Associate Professor of Plant Genomics', N'SYN-PLS-201',
        N'[SYNTHETIC] Joint appointment in Plant Sciences and Animal Science. Review of applications has begun.',
        @fDesc, @fPlan, NULL, DATEADD(day, -75, @today), DATEADD(day, -10, @today), 0, 3, 2,
        N'Jordan Plantmanager (Synthetic)', N'530-555-0102', N'rmplant@example.edu', 1, 1, 1, 0, 0, 1, @tpl, 'APLS');
SET @p2 = SCOPE_IDENTITY();
INSERT dbo.PosXDept (PositionID, DepartmentFIS, PrimaryDept) VALUES (@p2, 'APLS', 1), (@p2, 'AANS', 0);
INSERT dbo.PosXFileTypes (PositionID, FileTypeID) SELECT @p2, FileTypeID FROM dbo.FileTypes WHERE FileType IN ('CV', 'CoverLetter', 'ResearchInterests', 'Publication');
INSERT dbo.PosXSteps (PositionID, StepID) VALUES (@p2, 0), (@p2, 1), (@p2, 2), (@p2, 3);
EXEC #AddCommittee @p2, N'comm02', 'APLS', 1;
EXEC #AddCommittee @p2, N'rev01',  'AANS', 3;

/* ---- SYN-ANS-301 ---- */
EXEC #AddFile 'JobDescription',         N'SYN-ANS-301 position description.pdf',     N'Position Description',      @fDesc OUTPUT;
EXEC #AddFile 'SearchPlan',             N'SYN-ANS-301 search plan.pdf',              N'Search Plan',               @fPlan OUTPUT;
EXEC #AddFile 'FinalRecruitmentReport', N'SYN-ANS-301 final recruitment report.pdf', N'Final Recruitment Report',  @fFinal OUTPUT;
INSERT dbo.Templates (TemplateText, TemplateTypeID) VALUES (@refText, @ttRef); SET @tpl = SCOPE_IDENTITY();
INSERT dbo.Positions (PositionTitle, PositionNumber, ShortDescription, DescriptionFile, SearchPlanFile, FinalRecruitmentReportFile,
                      DatePosted, Deadline, AllowApps, NumReferences, NumPublications, HR_Rep, HR_Phone, HR_Email,
                      CommitteeView, FacultyView, Vote, FinalVote, Closed, AdminAccepted, TemplateID, PrimaryDepartmentFIS)
VALUES (N'Assistant Professor of Animal Nutrition', N'SYN-ANS-301',
        N'[SYNTHETIC] Search completed; position closed.',
        @fDesc, @fPlan, @fFinal, DATEADD(day, -240, @today), DATEADD(day, -200, @today), 0, 3, 0,
        N'Jordan Plantmanager (Synthetic)', N'530-555-0102', N'rmplant@example.edu', 0, 0, 0, 0, 1, 1, @tpl, 'AANS');
SET @p3 = SCOPE_IDENTITY();
INSERT dbo.PosXDept (PositionID, DepartmentFIS, PrimaryDept) VALUES (@p3, 'AANS', 1);
INSERT dbo.PosXFileTypes (PositionID, FileTypeID) SELECT @p3, FileTypeID FROM dbo.FileTypes WHERE FileType IN ('CV', 'CoverLetter', 'ResearchInterests');
INSERT dbo.PosXSteps (PositionID, StepID) VALUES (@p3, 0), (@p3, 1), (@p3, 2), (@p3, 3);
EXEC #AddCommittee @p3, N'comm02', 'APLS', 1;

/* ---- SYN-CHEM-102 ---- */
EXEC #AddFile 'JobDescription', N'SYN-CHEM-102 position description.pdf', N'Position Description', @fDesc OUTPUT;
INSERT dbo.Templates (TemplateText, TemplateTypeID) VALUES (@refText, @ttRef); SET @tpl = SCOPE_IDENTITY();
INSERT dbo.Positions (PositionTitle, PositionNumber, ShortDescription, DescriptionFile, SearchPlanFile, FinalRecruitmentReportFile,
                      DatePosted, Deadline, AllowApps, NumReferences, NumPublications, HR_Rep, HR_Phone, HR_Email,
                      CommitteeView, FacultyView, Vote, FinalVote, Closed, AdminAccepted, TemplateID, PrimaryDepartmentFIS)
VALUES (N'Lecturer in Analytical Chemistry', N'SYN-CHEM-102',
        N'[SYNTHETIC] Created by a recruitment manager; awaiting Dean''s Office approval.',
        @fDesc, NULL, NULL, @today, DATEADD(day, 60, @today), 1, 2, 0,
        N'Casey Chemmanager (Synthetic)', N'530-555-0101', N'rmchem@example.edu', 0, 0, 0, 0, 0, 0, @tpl, 'CHEM');
SET @p4 = SCOPE_IDENTITY();
INSERT dbo.PosXDept (PositionID, DepartmentFIS, PrimaryDept) VALUES (@p4, 'CHEM', 1);
INSERT dbo.PosXFileTypes (PositionID, FileTypeID) SELECT @p4, FileTypeID FROM dbo.FileTypes WHERE FileType IN ('CV', 'CoverLetter', 'TeachingInterests');
INSERT dbo.PosXSteps (PositionID, StepID) VALUES (@p4, 0), (@p4, 1), (@p4, 2), (@p4, 3);

/* ---- applicants ---- */
EXEC #AddApplicant N'dana.applicant@example.com',   N'Dana',   N'Synthetic',   N'Exampleville', N'CA', N'USA',    @prDana OUTPUT;
EXEC #AddApplicant N'lee.applicant@example.com',    N'Lee',    N'Example',     N'Sampletown',   N'OR', N'USA',    @prLee OUTPUT;
EXEC #AddApplicant N'parker.applicant@example.com', N'Parker', N'Placeholder', N'Testburg',     N'ON', N'Canada', @prParker OUTPUT;
EXEC #AddApplicant N'sidney.applicant@example.com', N'Sidney', N'Testcase',    N'Mockford',     N'TX', N'USA',    @prSidney OUTPUT;
EXEC #AddApplicant N'sam.applicant@example.com',    N'Sam',    N'Fictional',   N'Demoville',    N'WA', N'USA',    @prSam OUTPUT;

-- Dana
EXEC #AddApplication @p1, @prDana, N'dana.applicant@example.com', 1, 5, @ShortList = 1, @GetReferences = 1, @ApplicationID = @aDana OUTPUT;
EXEC #AddAppFile @aDana, 'CV',                N'Dana Synthetic CV.pdf';
EXEC #AddAppFile @aDana, 'CoverLetter',       N'Dana Synthetic cover letter.pdf';
EXEC #AddAppFile @aDana, 'ResearchInterests', N'Dana Synthetic research statement.pdf';
EXEC #AddAppFile @aDana, 'TeachingInterests', N'Dana Synthetic teaching statement.pdf';
EXEC #AddAppFile @aDana, 'Publication',       N'Publication.pdf', N'[Synthetic] Catalysis of imaginary bonds, J. Example Chem. 2024';
EXEC #AddAppFile @aDana, 'Publication',       N'Publication.pdf', N'[Synthetic] A survey of placeholder reactions, Example Lett. 2023';
EXEC #CompleteSteps @aDana, N'Postdoctoral Scholar', N'Example Institute of Technology', N'Chemistry', N'Example State University',
                    N'Female', N'Japanese/Japanese-American', N'Publication Advertisement', N'Example Chemistry Journal';
EXEC #AddReference @aDana, N'Dr.',   N'Alex',  N'Mentor (Synthetic)',    N'Example Institute of Technology', N'alex.mentor@example.org',    15, 0, N'SYN-UPL-DANA-1', 1;
EXEC #AddReference @aDana, N'Prof.', N'Blake', N'Advisor (Synthetic)',   N'Example State University',        N'blake.advisor@example.org',  15, 0, N'SYN-UPL-DANA-2', 1;
EXEC #AddReference @aDana, N'Dr.',   N'Casey', N'Colleague (Synthetic)', N'Sample College',                  N'casey.colleague@example.org', 15, 0, N'SYN-UPL-DANA-3', 0;

-- Lee
EXEC #AddApplication @p1, @prLee, N'lee.applicant@example.com', 0, 2, @Complete = 0, @ApplicationID = @aLee OUTPUT;
EXEC #AddAppFile @aLee, 'CV', N'Lee Example CV.pdf';
EXEC #AddReference @aLee, N'Dr.', N'Jordan', N'Referee (Synthetic)', N'Sample University', N'jordan.referee@example.org', NULL, 0, N'SYN-UPL-LEE-1', 0, 0;

-- Parker
EXEC #AddApplication @p2, @prParker, N'parker.applicant@example.com', 1, 20, @GetReferences = 1, @ApplicationID = @aParker OUTPUT;
EXEC #AddAppFile @aParker, 'CV',                N'Parker Placeholder CV.pdf';
EXEC #AddAppFile @aParker, 'CoverLetter',       N'Parker Placeholder cover letter.pdf';
EXEC #AddAppFile @aParker, 'ResearchInterests', N'Parker Placeholder research statement.pdf';
EXEC #AddAppFile @aParker, 'Publication',       N'Publication.pdf', N'[Synthetic] Genomes of fictional cultivars, Plant Example J. 2022';
EXEC #CompleteSteps @aParker, N'Assistant Professor', N'Example University of the North', N'Plant Biology', N'Example A&M',
                    N'Male', N'White/Caucasian (including the Middle East)', N'Professional Organization', N'Example Society of Plant Biologists';
EXEC #AddReference @aParker, N'Prof.', N'Morgan', N'Elder (Synthetic)',  N'Example University of the North', N'morgan.elder@example.org', 8, 0, N'SYN-UPL-PARK-1', 0;
EXEC #AddReference @aParker, N'Dr.',   N'Robin',  N'Peer (Synthetic)',   N'Example A&M',                     N'robin.peer@example.org',   8, 0, N'SYN-UPL-PARK-2', 0;
EXEC #AddReference @aParker, N'Dr.',   N'Skyler', N'Outside (Synthetic)', N'Example Research Station',       N'skyler.outside@example.org', NULL, 1, N'SYN-UPL-PARK-3', 0;

-- Sidney
EXEC #AddApplication @p2, @prSidney, N'sidney.applicant@example.com', 1, 12, @NoConsideration = 1, @ApplicationID = @aSidney OUTPUT;
EXEC #AddAppFile @aSidney, 'CV',                N'Sidney Testcase CV.pdf';
EXEC #AddAppFile @aSidney, 'CoverLetter',       N'Sidney Testcase cover letter.pdf';
EXEC #AddAppFile @aSidney, 'ResearchInterests', N'Sidney Testcase research statement.pdf';
EXEC #CompleteSteps @aSidney, N'Research Scientist', N'Example AgriTech Inc.', N'Genetics', N'Example Polytechnic', NULL, NULL, N'General Inquiry', NULL;
EXEC #AddReference @aSidney, N'Dr.', N'Avery', N'Supervisor (Synthetic)', N'Example AgriTech Inc.', N'avery.supervisor@example.org', 10, 0, N'SYN-UPL-SID-1', 1;

-- Sam
EXEC #AddApplication @p3, @prSam, N'sam.applicant@example.com', 1, 210, @ShortList = 1, @GetReferences = 1, @ApplicationID = @aSam OUTPUT;
EXEC #AddAppFile @aSam, 'CV',                N'Sam Fictional CV.pdf';
EXEC #AddAppFile @aSam, 'CoverLetter',       N'Sam Fictional cover letter.pdf';
EXEC #AddAppFile @aSam, 'ResearchInterests', N'Sam Fictional research statement.pdf';
EXEC #CompleteSteps @aSam, N'Lecturer', N'Example Veterinary College', N'Animal Science', N'Example State University',
                    N'Male', N'Mexican/Mexican-American/Chicano', N'UC Davis Position Announcement', NULL;
EXEC #AddReference @aSam, N'Prof.', N'Harper', N'One (Synthetic)',   N'Example Veterinary College', N'harper.one@example.org',   215, 0, N'SYN-UPL-SAM-1', 1;
EXEC #AddReference @aSam, N'Prof.', N'Emerson', N'Two (Synthetic)',  N'Example State University',   N'emerson.two@example.org',  215, 0, N'SYN-UPL-SAM-2', 1;
EXEC #AddReference @aSam, N'Dr.',   N'Finley', N'Three (Synthetic)', N'Example Dairy Institute',    N'finley.three@example.org', 215, 0, N'SYN-UPL-SAM-3', 1;

COMMIT;
GO
SET NOEXEC OFF;
GO
/* ---------- summary ---------- */
SET NOCOUNT ON;
SELECT p.PositionID, p.PositionNumber, p.PositionTitle,
       CASE WHEN p.Closed = 1 THEN 'CLOSED' WHEN p.AdminAccepted = 0 THEN 'PENDING' WHEN p.Deadline < GETDATE() THEN 'PAST DEADLINE' ELSE 'OPEN' END AS Status,
       CONVERT(varchar(10), p.Deadline, 120) AS Deadline,
       (SELECT COUNT(*) FROM dbo.Applications a WHERE a.PositionID = p.PositionID) AS Apps
FROM dbo.Positions p WHERE p.PositionNumber LIKE 'SYN-%' ORDER BY p.PositionNumber;
