# การอัปเดต AgentKit และการแชร์ฟีเจอร์ข้ามเครื่อง

**บันทึกการออกแบบ** อ้างอิง [AgentKit ที่ commit `d839c6a`](https://github.com/spnutz/agentkit/tree/d839c6a907673b4fb50aeb99900aa7a05d13a4fd) ข้อเสนอและผลตรวจด้านล่างใช้ประกอบการตัดสินใจ ดูวิธีติดตั้งที่รองรับใน [README](../../README.md#operate)

**คำถามหลัก** เมื่อ `machine/p-mac` รับอัปเดตจาก `main` แล้ว `install.sh` ควรใช้รายการ Skill ใน checkout ปัจจุบันเพื่อวางแผนติดตั้ง ถ้า Skill ที่เคยเปิดใช้หายไป จะรู้ได้อย่างไรว่าส่วนกลางเลิกแจก Skill นั้นแล้ว หรือเครื่องนี้อ่านไฟล์ต้นทางได้ไม่ครบ?

## ข้อมูลตั้งต้นที่ตรวจแล้ว

- ตอนตรวจไม่พบสาขา `machine/*` ใน AgentKit จึงใช้ `machine/p-mac` เป็นตัวอย่าง และตรวจพฤติกรรมการเปลี่ยนสาขาจากโค้ดกับการจำลอง
- `install.sh` เรียก `scripts/common.sh` ส่วนเมนูอยู่ใน `scripts/interactive.sh` โดย `skills/` คือสิ่งที่มีให้เลือก, `config/skills.conf` คือสิ่งที่ต้องการเปิดบน checkout นี้ และ `~/.agentkit/manifest.tsv` บันทึกสิ่งที่ AgentKit จัดการครั้งล่าสุด ต้องตรวจไฟล์จริงก่อนแก้หรือลบ
- บน revision นี้มี `agentkit-handoff` และ `agentkit-resume` แต่ registry เริ่มต้นว่าง การเรียก `./install.sh` ใน terminal ให้เลือก Skill และยืนยันก่อนเขียน ส่วน `--dry-run` ใช้ registry ปัจจุบัน และ `--non-interactive` ใช้ registry โดยไม่ถามยืนยัน
- ระบบประกอบ shared rules กับคำสั่งเฉพาะ Codex หรือ Antigravity ไว้ใน managed block และเก็บ snapshot แยกจาก checkout การเปลี่ยน branch จึงยังไม่เปลี่ยนไฟล์ที่ติดตั้งจนกว่าจะรัน installer

## แนวทางที่เสนอสำหรับการพัฒนาและรับอัปเดต

| สถานการณ์ | แนวทางที่เสนอสำหรับ AgentKit |
|---|---|
| รู้ตั้งแต่ต้นว่าใช้ร่วมกัน | แตก `feat/*` หรือ `fix/*` จาก `origin/main` ที่อัปเดตแล้ว ทดสอบและเปิด PR เข้า `main` |
| เปิดใช้ Skill เฉพาะเครื่อง | เก็บรายการใน `config/skills.conf` ของ `machine/<ชื่อเครื่อง>` และรักษาค่าเริ่มต้นบน `main` ให้ว่าง |
| ทดลองฟีเจอร์บนเครื่องแล้วอยากแชร์ | สร้าง branch ใหม่จาก `main` เลือกเฉพาะ commit หรือส่วนของ diff ที่ใช้ร่วมกัน ตรวจ dependency, path, ข้อมูลส่วนตัวและข้อมูลบริษัทก่อนทำ PR หลีกเลี่ยงการ merge ทั้ง machine branch เข้า `main` |
| รับอัปเดตบนเครื่อง | ตรวจ working tree และ diff แล้วจึง fetch และ merge `origin/main` เข้า machine branch ตรวจผลรวมโดยเฉพาะ registry จากนั้นดู `./install.sh --dry-run` ก่อนเลือกและยืนยันผ่าน `./install.sh` แล้วตรวจด้วย `./scripts/doctor.sh` |
| ต้องการเฉพาะ patch | พิจารณา release tag ที่มีประวัติตรงกับรุ่นที่ต้องการ หรือเลือก commit ที่แยกได้พร้อมตรวจ dependency การ merge tag เก่าไม่ทำให้ branch ที่ใหม่กว่าย้อนรุ่น |

Git worktree ช่วยให้พัฒนาบน branch ใหม่ได้โดยไม่ต้องสลับ checkout ที่ใช้จริง แต่ถ้าใช้ HOME เดียวกัน การติดตั้งจากทั้งสอง worktree จะกระทบปลายทางเดียวกัน

**การระบุเวอร์ชัน** `v3` คือรุ่นของรูปแบบ manifest ส่วน branch และ commit ระบุที่มาของการติดตั้ง เริ่มจากการ merge ผ่าน Git และเลือกแชร์เฉพาะส่วนที่ต้องการก่อน แนวคิดเรื่องไฟล์ `VERSION`, release tags, `update.sh`, profiles, `install.sh promote` และ `agentkit-promote` ยังเป็นข้อเสนอสำหรับ AgentKit

## บทเรียนจาก tnptop/ccsetup

- [README ส่วน Machine branches](https://github.com/tnptop/ccsetup#machine-branches) ให้ทำงานส่วนกลางบน branch จาก `main` แล้วนำ `main` กลับเข้าแต่ละเครื่อง ตัวอย่างจริงมี [machine/thanapbh](https://github.com/tnptop/ccsetup/commit/dac1653cee6b155054d61b0b0b44c6d74eecab13) และ [machine/tnptop](https://github.com/tnptop/ccsetup/commit/fe77fbc45c595066203ef6de1884f852055d0528)
- [PR #31](https://github.com/tnptop/ccsetup/pull/31) เป็นตัวอย่าง `feat/cross-review → main` ส่วน [PR #17](https://github.com/tnptop/ccsetup/pull/17) คัดเฉพาะงานจาก `machine/thanapbh` มาเป็น 2 commits บน `promote-shared` แล้ว merge เข้า `main` โดยเว้นค่าขององค์กรและเครื่องนั้นไว้
- [promote-to-shared](https://github.com/tnptop/ccsetup/blob/main/claude/skills/promote-to-shared/SKILL.md) ใช้ `./install.sh promote <path>` คัดลอกไฟล์ที่เลือกจาก HOME เข้า checkout ปัจจุบัน การสร้าง branch และ PR แยกจากคำสั่งนี้ ถ้าทดลองใน Git อยู่แล้วใช้ diff หรือ commit ที่เลือกได้เลย สำหรับ AgentKit ต้องระวังการคัดลอก AGENTS.md กลับ เพราะไฟล์ปลายทางรวมหลายแหล่งและอาจมีข้อความส่วนตัว
- [PR #23](https://github.com/tnptop/ccsetup/pull/23) อัปเดตชุด Skill และ [PR #24](https://github.com/tnptop/ccsetup/pull/24) เพิ่มการถอน Skill ที่เคยอยู่ใน lock เดิม แต่หายจากทั้ง lock ใหม่และ directory ต้นทาง โดยเก็บสำรองไว้ AgentKit ใช้ registry ระบุสิ่งที่เลือกเปิด จึงต้องแยกให้ชัดระหว่าง “เครื่องนี้ไม่ได้เลือก” กับ “ส่วนกลางเลิกแจกแล้ว”

## ผล audit ที่ควรติดตาม

เลขบรรทัดอ้างอิง revision ด้านบน ผลจากการอ่านโค้ดและจำลองในหน่วยความจำบน Linux/Bash 5.2 ผ่านการตรวจ syntax ของ 9 scripts แล้ว ยังไม่ได้รันชุดทดสอบเต็มบน macOS/Bash 3.2 หรือทดสอบการโหลดจริงใน Agent Client

| ประเด็น | หลักฐานและผลที่พบ |
|---|---|
| H1 การค้นหา Skill | `scripts/interactive.sh:65–76,193–203` ถ้า directory หายทั้งชุด เมนูอาจเสนอถอนทุก Skill และล้าง registry หลังยืนยัน จำลอง 2 Skills ได้ 4 รายการลบและ 2 รายการแก้ไข ถ้า directory ยังอยู่แต่ขาด Skill ที่เลือกไว้ การตรวจที่บรรทัด 104–117 จะหยุดแทน |
| H2 การกู้คืน | `scripts/common.sh:196–205,242–255` หาก rename สำเร็จแล้วอ่าน identity ล้มเหลวก่อนเพิ่ม done_count การย้อนกลับอาจข้ามไฟล์ล่าสุด ยืนยันด้วยการจำลองให้ stat ล้มเหลว |
| H3 การเปลี่ยนระหว่างเปิดเมนู | `scripts/common.sh:483–507,545–550` การโหลด registry ใหม่โดยไม่เทียบกับตอนเปิดเมนูอาจเขียนทับสิ่งที่แก้ภายหลัง ควรตรวจ branch, revision, registry และ source ซ้ำก่อนเขียน |
| M1–M3 ความสม่ำเสมอ | สลับโหมดเมื่อ registry เรียงย้อนลำดับทำให้ manifest เปลี่ยนซ้ำ การเปลี่ยน branch ในโหมดอัตโนมัติมีแค่คำเตือน และการเลือก Skill ใหม่สร้าง registry ทับ comments เดิม ดู `scripts/common.sh:302–353,535–550` และ `scripts/interactive.sh:41–63,262–270` |
| M4–M6 การวินิจฉัยและทดสอบ | Doctor อาจพลาดสิทธิ์ execute และ branch drift บางกรณี Git error อาจถูกตีความเป็น unborn หรือ clean ดู `scripts/common.sh:60–65,483–487,526–537` ส่วน `tests/interactive.sh:30–33,187–221` นับ backup ที่ตั้งใจเก็บไว้ใน snapshot และการใช้ `! grep` ลำพังกับ `set -e` อาจทำให้ assertion ล้มเหลวโดย test ยังผ่าน |
| L1–L4 การดูแลต่อ | จำกัดเลขเมนูที่ใหญ่เกินไป ตรวจ front matter ให้รัดกุม แยกหน้าที่ใน common.sh และใช้ fixture สำหรับ interactive tests ที่ไม่ขึ้นกับ Skill จริงของแต่ละเครื่อง |

## คำถามและการทดสอบสำหรับงานถัดไป

1. ตรวจ branch, HEAD และสถานะไฟล์ปัจจุบัน เทียบกับ revision ที่ตรวจไว้ก่อนใช้เลขบรรทัดในตาราง
2. กำหนดหลักฐานที่เพียงพอสำหรับการถอน Skill ใน H1 แยกกรณีเพิ่ม Skill, อัปเดต Skill เดิม, ยกเลิกจากส่วนกลาง, ผู้ใช้เลือกปิดเอง และไฟล์ต้นทางหายหรืออ่านไม่ได้ ระบุผลที่คาดหวังทั้งในโหมด interactive และ non-interactive
3. ทดสอบ H1–H3 บน macOS ใน HOME แยก รวมถึงจำลองความล้มเหลวหลัง rename และการเปลี่ยน registry ระหว่างเปิดเมนู เมื่อติดตั้งซ้ำด้วยข้อมูลชุดเดิมแม้สลับโหมด จำนวนไฟล์ที่ต้องเปลี่ยนควรเป็นศูนย์

**การส่งต่อข้ามเครื่อง** อ้างอิงบันทึกนี้ใน Git เพื่อแชร์บริบทการออกแบบ ส่วน [Project handoffs](../../README.md#project-handoffs) เก็บความคืบหน้าของงานไว้ในเครื่องตาม physical worktree และ branch
