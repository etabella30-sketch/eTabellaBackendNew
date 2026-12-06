import { Body, Controller, Get, Post, Query, Req, UsePipes, ValidationPipe } from '@nestjs/common';
import { caseAccessAssignedOnly } from '@app/global/case-access';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { TaskService } from '../../services/task/task.service';
import { TaskCreateReq, TaskCreateReqV2, TaskCreateRes, TaskDetailReq, TaskFactDetailReq, TasklistReq, TasklistRes, TaskUpdateProgressReq, taskUpdateStatusReq } from '../../interfaces/task.interface';

import { CaseAccessSessionRoute } from '@app/permissions';

@ApiBearerAuth('JWT')
@ApiTags('task')
@Controller('task')
export class TaskController {

    constructor(private readonly taskService: TaskService) {
    }

    @Post('taskBuilder')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getCreate(@Body() body: TaskCreateReq): Promise<TaskCreateRes> {
        // 403 / 500 before anything is written (task-access.ts); decides whether the assignees may change.
        const { assign } = await this.taskService.authorizeTaskBuild(body, 'ids');
        const res = await this.taskService.taskCreate(body);
        body.nTaskid = res.nTaskid; // get the task id from the first result
        try {
            await this.taskService.createTaskDetail(body);
        } catch (error) { }
        try {
            await this.taskService.createTaskReminder(body);
        } catch (error) { }
        if (assign) {
            try {
                await this.taskService.createTaskAssign(body);
            } catch (error) { }
        }


        return res;
    }

    @Post('updateTask')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async createTaskDetail(@Body() body: TaskCreateReq): Promise<TaskCreateRes[]> {
        return await this.taskService.updateTask(body);
    }

    @Post('taskdelete')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async taskDelete(@Body() body: TaskDetailReq): Promise<any> {
        return await this.taskService.taskDelete(body);
    }


    @Get('gettask')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getTasklist(@Query() query: TasklistReq, @Req() req?: unknown): Promise<any> {
        const res = await this.taskService.getTasklist(query);
        // Task 31 fix round 1 (I2): a caller here only through a session assignment (no active team row) gets their own
        // tasks only (B2 owner + assignment), never the ones shared with them, nor those tasks' share rows.
        if (!caseAccessAssignedOnly(req) || !Array.isArray(res) || !Array.isArray(res[0])) return res;
        const me = String(query?.nMasterid ?? '').toLowerCase();
        const own = res[0].filter((t: any) => String(t?.nCreateId ?? '').toLowerCase() === me);
        const ids = new Set(own.map((t: any) => String(t?.nTaskid ?? '').toLowerCase()));
        return [own, Array.isArray(res[1]) ? res[1].filter((s: any) => ids.has(String(s?.nTaskid ?? '').toLowerCase())) : res[1], ...res.slice(2)];
    }


    @Get('gettaskdetail')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getTaskDetail(@Query() query: TaskDetailReq): Promise<any> {
        return await this.taskService.getTaskDetail(query);
    }


    @Post('facttaskdelete')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async facttaskdelete(@Body() body: TaskFactDetailReq): Promise<any> {
        return await this.taskService.facttaskdelete(body);
    }


    @Post('updateTaskProgress')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async updateTaskStatus(@Body() body: TaskUpdateProgressReq): Promise<TaskCreateRes[]> {
        return await this.taskService.updateTaskProgress(body);
    }

    @Post('taskBuilder/v2')
    @UsePipes(new ValidationPipe({ transform: true }))
    async taskBuilder(@Body() body: TaskCreateReqV2): Promise<TaskCreateRes> {
        // 403 / 500 before anything is written (task-access.ts); decides whether the assignees may change.
        const { assign } = await this.taskService.authorizeTaskBuild(body, 'objects');
        const res = await this.taskService.taskCreateV2(body);
        body.nTaskid = res.nTaskid; // get the task id from the first result

        try {
            await this.taskService.createTaskDetailV2(body);
        } catch (error) { }
        try {
            await this.taskService.createTaskReminderV2(body);
        } catch (error) { }
        if (assign) {
            try {
                await this.taskService.createTaskAssignV2(body);
            } catch (error) { }
        }





        return res;
    }



    @Post('taskBuilder/updatestatus')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async taskUpdateStatus(@Body() body: taskUpdateStatusReq): Promise<TaskCreateRes> {
        return  await this.taskService.updateTaskStatus(body);;
    }



    @Get('gettaskdetail/v2')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async getTaskDetailV2(@Query() query: TaskDetailReq): Promise<any> {
        return await this.taskService.getTaskDetailV2(query);
    }

}
