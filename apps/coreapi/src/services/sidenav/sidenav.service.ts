import { DbService } from '@app/global/db/pg/db.service';
import { BadRequestException, Injectable } from '@nestjs/common';
import { unsafeContactListQuery, unsafeFilteredListQuery } from '@app/api-kernel';
import { fileContact, sidenaveData, taskFileReq, tasksbyissues, taskStatusUpdate } from '../../interfaces/sidenav.interface';
import { assertTaskAccess } from '../task/task-access';
// import { ContactFgaService } from '../contact-fga/contact-fga.service';
// import { TaskfgaService } from '../fga/taskfga/taskfga.service';

@Injectable()
export class SidenavService {

  constructor(private db: DbService,
    //  private contactFgaService: ContactFgaService,
    //  private taskFgaService: TaskfgaService
    ) {

  }



  async getTaskByIssue(query: tasksbyissues): Promise<any[]> {
    // const taskIds = await this.taskFgaService.getUserTasksInCase(query.nCaseid, query.nMasterid);
    // query['jTaskids'] = taskIds;
    query["ref"] = 3;
    let res = await this.db.executeRef('sidenave_tasks_facttasks', query);
    if (res.success) {
      try {
        return res.data;
      } catch (error) {
        return []
      }
    } else {
      return []
    }
  }



  async getDataByFunction(query: sidenaveData, fn_name: string): Promise<any[]> {
    // These procedures hand jFilter to the SQL filter builder (security finding V3): refuse what could leave its place.
    if (unsafeFilteredListQuery(query as unknown as Record<string, unknown>)) throw new BadRequestException({ msg: -1, value: 'This request is not valid.' });
    if (fn_name == 'sidenave_tasks_filetasks') {
      // const taskIds = await this.taskFgaService.getUserTasksInCase(query.nCaseid, query.nMasterid);
      // query['jTaskids'] = taskIds;
      query["ref"] = 3;
    }
    if( fn_name == 'sidenave_tasks_facttaskissues'){
      // const taskIds = await this.taskFgaService.getUserTasksInCase(query.nCaseid, query.nMasterid);
      // query['jTaskids'] = taskIds;     
    }
    let res = await this.db.executeRef(fn_name, query);
    if (res.success) {
      try {
        return fn_name == 'sidenave_tasks_filetasks' ? res.data : res.data[0];
      } catch (error) {
        return []
      }
    } else {
      return []
    }
  }



  async getFileContactByFunction(query: fileContact, fn_name: string): Promise<any[]> {
    // const contactPermissions =
    //   await this.contactFgaService.getContactPermissionsJson(query.nMasterid);

    // // 2. Extract contact IDs that user can view
    // query['jContactIds'] = contactPermissions
    //   .filter((p) => p.view)
    //   .map((p) => p.contactId);

    // et_sidenav_filecontacts_list glues the search text into its SQL with no escaping (security finding V3).
    if (unsafeContactListQuery(query as unknown as Record<string, unknown>)) throw new BadRequestException({ msg: -1, value: 'This request is not valid.' });
    let res = await this.db.executeRef(fn_name, query);
    if (res.success) {
      try {
        return res.data[0];
      } catch (error) {
        return [];
      }
    } else {
      return [];
    }
  }

  /**
   * sidenav/task/status/update (the legacy task table's "Mark as complete" / "Revert back to
   * incomplete"): et_sidenav_task_update_status writes TaskDetail.cStatus and nProgress of whatever
   * nTaskid it is given, so the caller must hold the task's status right first (creator, assignee or
   * global admin, active member of the task's case), the rule of task/updateTaskProgress and
   * taskBuilder/updatestatus. 403 / 500 from the gate, nothing written before it passes.
   */
  async updateTaskStatus(body: taskStatusUpdate): Promise<any[]> {
    await assertTaskAccess(this.db, body?.nMasterid, body?.nTaskid, 'status');
    let res = await this.db.executeRef('sidenav_task_update_status', body);
    if (res.success) {
      try {
        return res.data[0];
      } catch (error) {
        return [];
      }
    } else {
      return [];
    }
  }

  async getTaskFiles(body: taskFileReq): Promise<any[]> {
    let res = await this.db.executeRef('sidenave_tasks_filetasks_files', body);
    if (res.success) {
      try {
        return res.data[0];
      } catch (error) {
        return [];
      }
    } else {
      return [];
    }
  }

}
